# Home Assistant at my parents' — plan

Status: **Not started.** A dry run proved the camera and the Home Assistant integration
work together (2026-12-07); everything gets factory reset and set up from scratch on
site, following this page.

## Goal

A small, self-contained Home Assistant setup at my parents' house that **they own**, and
that I can maintain remotely:

- Home Assistant OS on a Raspberry Pi 4, with one Reolink camera;
- Frigate recording on motion, with no object detection (the Pi can't do it well);
- notifications on their phones when the camera sees a person;
- remote access for them (their phones) and for me (debugging, deploys from this repo).

Start small: more devices, or a stronger box for Frigate's object detection, come later
if they want them.

## Decisions

| Topic | Decision | Why |
|---|---|---|
| Hardware | Raspberry Pi 4 (8 GB), 32 GB SD card, 1 TB USB **hard drive**, one Reolink camera | What's available |
| Storage | Boot from the SD card; the hard drive is Home Assistant's **data disk** | Booting from a spinning drive is slow; the data disk keeps nearly all writes off the SD card |
| Users | Both parents are **admins**; my mom is the **owner** (the first account, which can't be removed) | It's theirs. Admins also see the Frigate panel, which non-admins can't |
| My access | My own admin account, plus the Terminal & SSH add-on for `just hass-*` | Revocable by them; my token is tied to my account |
| Tailscale | **Their own tailnet**, the Pi shared to my account | They own it; either side can end the share |
| Their remote access | The Tailscale app on their phones | Free. Notifications arrive without it; only opening Home Assistant away from home needs it |
| Camera in Home Assistant | The **Reolink integration** (admin camera user) | The camera's own person detection drives notifications, plus live view and camera controls |
| Frigate | The add-on, **recording only**: `detect` off, motion recording, 7 days | Object detection on the Pi's CPU would saturate it |
| Repo | Instance `parents` under `homeassistant/`: `configuration.yaml`, packages | The plumbing stays robust; see below for what stays in the UI |
| Dashboards and their own automations | Made in the **UI** | So they can change them. Repo YAML is read-only in the UI |

What lives where follows [Home Assistant configuration](../operations/home-assistant.md):
the repo owns `configuration.yaml`, `packages/` and `secrets.yaml`, and a deploy replaces
them whole. Everything else (integrations, add-ons, UI dashboards, UI automations) is
theirs and stays on the Pi. An automation from a package shows in their UI read-only, but
they can still switch it off.

## Before leaving

Bring:

- a laptop with this repo, the devshell working, and my SSH key; Raspberry Pi Imager
  installed;
- an SD card reader;
- the Pi's **official power supply** (5.1 V, 3 A). A USB-powered 2.5" hard drive draws a
  lot on spin-up, and a weak supply means random disconnects. A **powered USB hub** as a
  backup, in case the undervoltage warning shows up anyway;
- Ethernet cables, for the Pi and, if it can reach, the camera;
- the access to their **router** (the ISP box's admin password), for DHCP reservations.

Agree with them beforehand:

- which account the Tailscale tailnet hangs off (my mom's Google, Apple or Microsoft
  account), and that they bring the phone that can confirm a login;
- where the camera goes, and what it will see (see [Camera placement](#camera-placement)).

## 1. Factory reset

- **Camera:** hold the reset pinhole about 10 seconds, until it announces the reset.
- **SD card:** in Raspberry Pi Imager, pick *Raspberry Pi 4* → *Other specific-purpose OS*
  → *Home assistants and home automation* → *Home Assistant OS* (the Pi 4 image), and
  write it to the SD card. This erases it.
- **Hard drive:** nothing to do. Moving the data disk in step 3 wipes it.

## 2. Home Assistant OS, first boot

1. SD card in the Pi, Ethernet to the router, hard drive plugged in, then power.
2. The first boot takes up to about 20 minutes (it downloads the latest version). Open
   `http://homeassistant.local:8123`, or the Pi's IP from the router's DHCP list.
3. **Onboarding, with my mom at the keyboard:** her account is the first one, so she is
   the owner. Then the house's location, time zone, units and language (theirs), and the
   analytics choices.
4. In the router, give the Pi a **DHCP reservation** (fixed IP).
5. Settings → Devices & services: accept the **Raspberry Pi Power Supply Checker** if
   it's offered. It raises a repair if the Pi sees undervoltage. If it does, put the hard
   drive on the powered hub.

## 3. Data disk, then updates

1. Settings → System → Storage → **Move data disk**, pick the hard drive. It gets
   formatted, and Home Assistant restarts on it.
2. Check that Storage now shows the hard drive as the data disk.
3. Settings → System → Updates: install everything (OS, Core, Supervisor).

Doing this before any add-on means nothing has to move later.

## 4. Users

Settings → People → Add person, each with a login and **Administrator** on:

- my dad;
- me (`snyssen`), so my actions show up as mine and my token can be revoked on its own.

## 5. Tailscale

1. Create the tailnet at <https://login.tailscale.com> with my mom's account (the one
   agreed on). This is the tailnet's owner.
2. In Home Assistant: Settings → Add-ons → Add-on store, install **Tailscale**, start it,
   open its Web UI and log in with that account.
3. In their Tailscale admin console:
   - rename the machine to something clear (`<pi>` below);
   - ⋯ → **Disable key expiry** on it. Otherwise it drops off after 180 days, and
     getting it back needs someone on site;
   - ⋯ → **Share** → invite my account; accept the invite on my side.
4. Check from my laptop, on my tailnet: `http://<pi>:8123` opens. If the short name
   doesn't resolve, use the name or the `100.x` address my admin console shows for the
   shared machine.
5. Install the **Tailscale app** on their phones, logged in to their tailnet (invite my
   dad as a user if he has his own account, or both use my mom's).

## 6. Repo access

1. Settings → Add-ons → **Terminal & SSH**: put my SSH public key under
   `authorized_keys`, set the port to `22` under Network, start it. Check:

    ```sh
    ssh root@<pi> ls /homeassistant/configuration.yaml
    ```

2. On my machine, add to `.envrc`:

    ```sh
    export HASS_PARENTS_URL=http://<pi>:8123
    export HASS_PARENTS_SSH=root@<pi>
    ```

3. Logged in to Home Assistant as **me**: profile → Security → Long-lived access tokens
   → Create token. Then `just hass-setup parents` and paste it.
4. `just hass-pull parents`. It creates `homeassistant/parents/config/` from the Pi's
   `configuration.yaml`. A fresh install has no `secrets.yaml`, which is fine.
5. Add to `homeassistant/parents/config/configuration.yaml`:

    ```yaml
    homeassistant:
      packages: !include_dir_named packages
    ```

    and create the folder with a first package (step 9 provides one, or a placeholder
    `.gitkeep`). Then `just hass-deploy restart parents`.

## 7. Camera

### Camera placement

If it films outside the house, frame it on their own property: not the street, not the
neighbours'. Reolink's privacy masks can black out what can't be avoided. Check what
Belgian camera law asks for that setup (possibly a declaration on
<https://www.declarationcamera.be> and a pictogram) before turning recording on.

### Setup in the Reolink app

1. Add the camera in the **Reolink app** on my phone, on their network. Set the `admin`
   password: **20 characters or fewer, letters and digits only**. Longer passwords pass
   in the app but the HTTP API rejects them (that's what broke the dry run), and symbols
   like `@ : / #` break RTSP URLs.
2. Update the firmware. Set the time zone, with NTP on.
3. Network → Advanced → Server settings: **HTTP on**, **RTSP on**, **ONVIF on**
   (the integration's events use it). HTTPS and RTMP can stay off.
4. Video: the **sub stream in H.264** (usually the default). Leave the main stream as it
   is: Frigate only copies it.
5. Users: add a `frigate` user with the plain *user* role, same password rules. It only
   reads streams.
6. Detection: draw the detection zone and set the sensitivity for people. The camera's
   own AI drives the notifications.
7. Turn off the Reolink app's own push notifications, so they don't arrive twice.
8. In the router, give the camera a **DHCP reservation** (`<camera ip>` below).

### Home Assistant

Settings → Devices & services: add **Reolink** (it's usually discovered) with the
`admin` user, Port empty, HTTPS off. Note the entity names it creates. They look like
`camera.<name>_fluent` (sub stream), `camera.<name>_clear` (main) and
`binary_sensor.<name>_person`.

## 8. Frigate

1. Settings → Add-ons → Add-on store → ⋮ → Repositories, add
   `https://github.com/blakeblackshear/frigate-hass-addons`. Install **Frigate**, the
   plain one, not *Full Access* (no hardware acceleration to give it). Don't start it
   yet.
2. Create its config, over SSH (`ssh root@<pi>`), at
   `/addon_configs/ccab4aaf_frigate/config.yml` (check the folder's name with
   `ls /addon_configs/`). The camera's id (`garden` here) is lowercase, no spaces:

    ```yaml
    mqtt:
      enabled: false

    go2rtc:
      streams:
        garden:
          - rtsp://frigate:<password>@<camera ip>:554/Preview_01_main
        garden_sub:
          - rtsp://frigate:<password>@<camera ip>:554/Preview_01_sub

    cameras:
      garden:
        ffmpeg:
          inputs:
            - path: rtsp://127.0.0.1:8554/garden
              input_args: preset-rtsp-restream
              roles: [record]
            - path: rtsp://127.0.0.1:8554/garden_sub
              input_args: preset-rtsp-restream
              roles: [detect] # motion detection reads this stream
        detect:
          enabled: false # no object detection: too heavy for the Pi
        record:
          enabled: true
          motion:
            days: 7
    ```

    The password sits in this file in plain text, on their Pi only, and the `frigate`
    camera user can only watch. It moves to SOPS once the repo pushes this file (see
    [Later](#later)).

3. Start Frigate, turn on **Show in sidebar**, open it. Check:
    - the camera shows live;
    - System → the CPU stays reasonable (decoding the sub stream in software is light
      on a Pi 4);
    - after something moves, a recording appears under Review → Motion.
4. Settings (in Frigate) → Masks / Zones: draw **motion masks** over what moves all
   the time (trees, the street, the timestamp overlay). Without them it records all
   day.

## 9. Notifications

1. Install the **Home Assistant companion app** on their phones, each logged in to their
   own account. In the app's settings (Settings → Companion app → server):
    - internal URL `http://<pi LAN ip>:8123`, with the house's Wi-Fi as home network
      (iOS asks for location access to tell);
    - external URL `http://<pi>:8123` (through Tailscale).
2. Rename the phones in Settings → Devices so their notify services read well:
   `notify.mobile_app_<phone>`.
3. Add `homeassistant/parents/config/packages/camera.yaml`, a switch they can flip, and
   the notification:

    ```yaml
    # Notify both phones when the camera's own AI sees a person, with a snapshot.
    # Muted with the "Camera notifications" switch.
    input_boolean:
      camera_notifications:
        name: Camera notifications
        icon: mdi:bell-ring

    notify:
      - platform: group
        name: parents
        services:
          - action: mobile_app_<mom's phone>
          - action: mobile_app_<dad's phone>

    automation:
      - id: camera_person_notification
        alias: Camera — person detected
        mode: single
        triggers:
          - trigger: state
            entity_id: binary_sensor.<name>_person
            to: "on"
        conditions:
          - condition: state
            entity_id: input_boolean.camera_notifications
            state: "on"
        actions:
          - action: notify.parents
            data:
              title: Camera
              message: Someone is in front of the camera.
              data:
                image: /api/camera_proxy/camera.<name>_fluent
          # At most one notification every 2 minutes.
          - delay: "00:02:00"
    ```

    Translate the texts into their language. Then `just hass-deploy restart parents`
    (new `notify` group and helper).
4. Turn the switch on, walk in front of the camera, check both phones. The snapshot only
   loads when the phone can reach Home Assistant (at home, or with Tailscale on).

## 10. Backups

Settings → System → Backups:

- **automatic backups**, daily, keeping 7, on the data disk;
- **leave out Media**: that's where Frigate's recordings are;
- save the **backup encryption key** (the emergency kit) in my password manager, and give
  them a copy;
- optional, off-site: the Google Drive backup location, in their Google account.

## 11. Hand-over

With them:

- build their dashboard **in the UI**, together: the camera card (live view), the
  notifications switch, anything else they want. It's theirs to change;
- show the Frigate panel (recordings, under Review → Motion), on the phone app too;
- explain the split: the camera notification comes from my side (read-only for them, but
  they can switch it off), anything they make in the UI is theirs;
- updates: they can leave them to me, I'll do them remotely after checking the release
  notes.

## 12. Back home

- Commit `.envrc` and `homeassistant/parents/` (stage the folder first).
- Move what still matters from this page into
  [Home Assistant configuration](../operations/home-assistant.md) (the `parents`
  instance, its setup), then delete this plan or move it to the archive.

## Later

- **Frigate's config in the repo:** extend `scripts/hass-sync.sh` to push
  `homeassistant/parents/frigate/config.yml` to `/addon_configs/…` and restart the add-on;
  the camera credentials go to SOPS then.
- **Object detection:** a Google Coral on the Pi (check Frigate's support first), or a
  small Intel box (N100 class) running Frigate with OpenVINO, like at home.
- **Frigate integration in Home Assistant** (HACS + Mosquitto): Frigate's cameras and
  recordings on dashboards and in notifications. Not needed while the Frigate panel is
  enough for them.

## Done when

- [ ] The Pi runs from the SD card with the hard drive as data disk, no undervoltage.
- [ ] Both parents and I have admin accounts; my mom is the owner.
- [ ] The Pi is on their tailnet, key expiry off, shared to me; `http://<pi>:8123`
      opens from my laptop and from their phones on mobile data.
- [ ] `just hass-diff parents` reports the Pi matches the repo.
- [ ] Frigate records on motion, with masks drawn; the CPU stays reasonable.
- [ ] Both phones get a person notification with a snapshot, and the switch mutes it.
- [ ] Daily backups run without Media; the encryption key is saved.
