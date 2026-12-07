# Home Assistant configuration

Home Assistant runs as the `haos` VM (Home Assistant OS) on `hypervisor-01`. Part of its
configuration is kept in this repo, under `homeassistant/home/`, and pushed to it with
`just hass-deploy`. Other Home Assistant instances can be managed the same way, each in
its own folder: see [Other instances](#other-instances).

| In `homeassistant/home/`             | On haos              | What it holds                                                         |
| ------------------------------------ | -------------------- | --------------------------------------------------------------------- |
| `config/configuration.yaml`          | `configuration.yaml` | The main file: what it loads, and the YAML dashboards' registrations   |
| `config/packages/`                   | `packages/`          | One file per concern (`frigate.yaml`, …), each mixing automations, scripts, MQTT entities, helpers… |
| `config/dashboards/`                 | `dashboards/`        | Dashboards in YAML mode                                                |
| `secrets.sops.yaml`                  | `secrets.yaml`       | Every `!secret` value, encrypted with SOPS                             |

Only these belong to the repo, and a deploy replaces them on haos as a whole: a file (or
a secret) deleted here is deleted there. Everything else stays on haos, managed from the
UI:

- integrations and devices (`.storage/`), which Home Assistant mostly can't take from YAML;
- automations, scripts and scenes made in the UI (`automations.yaml`, `scripts.yaml`,
  `scenes.yaml`), which `configuration.yaml` keeps including;
- add-ons and their configuration (Mosquitto's users, say), which Supervisor keeps.

Automations from a package show in the UI, but read-only: they are edited here. A
reasonable split is to draft in the UI, then move what is done into a package.

## Recipes

```sh
just hass-setup           # once: store a long-lived access token in .envrc.private
just hass-pull            # once: adopt haos's configuration.yaml and secrets.yaml into the repo
just hass-diff            # what a deploy would change
just hass-deploy          # push, check, reload the YAML configuration
just hass-deploy restart  # push, check, restart Home Assistant
```

Every recipe takes the instance as its optional last argument, `home` when left out:
`just hass-diff home` is `just hass-diff`.

`hass-deploy` shows the diff and asks before changing anything. Then it copies the files
(keeping the previous ones in `.repo-backup/` on haos), and runs Home Assistant's config
check. If the check fails, it puts the previous files back and stops, so a broken file
never gets reloaded.

A reload covers automations, scripts, MQTT entities, templates and most other YAML. A
**restart** is needed for a package that sets up a new integration, a new dashboard, or a
change to `configuration.yaml`'s top-level keys. A changed YAML dashboard shows after
**Refresh** in its ⋮ menu.

Files travel over SSH to the Terminal & SSH add-on; the check and the reload go through
Home Assistant's REST API (`HASS_URL` in `.envrc`). Both defaults can be overridden in
`.envrc.private`: `HASS_SSH` (`root@192.168.1.12`) and `HASS_CONFIG_DIR`
(`/homeassistant`).

## Secrets

`homeassistant/home/secrets.sops.yaml` holds every value `configuration.yaml` and the packages
read with `!secret`, encrypted for the breakglass key and the maintainer's own keys
(`.sops.yaml`): haos never decrypts it, the machine running the deploy does. Edit it like
any other SOPS file:

```sh
just sops-update homeassistant/home/secrets.sops.yaml
```

A deploy writes it to haos as `secrets.yaml` (mode 600), whole, so a secret added on haos
by hand is removed by the next deploy: add it here instead. The values never touch the
deploying machine's disk and are never printed: `hass-diff` and `hass-deploy` list the
secrets they would add, change or remove by name only, and `hass-pull` encrypts haos's
file as it arrives. A secret that only something non-reloadable reads (an integration's
YAML setup, say) takes effect with `just hass-deploy restart`.

## First-time setup

1. **Terminal & SSH add-on.** In Home Assistant, Settings → Add-ons → Add-on store, install
   **Terminal & SSH**. In its Configuration tab, add your SSH public key under
   `authorized_keys`, and under Network set the port to `22`. Start it, then check from
   here:

    ```sh
    ssh root@192.168.1.12 ls /homeassistant/configuration.yaml
    ```

    If the file lives elsewhere, set `HASS_CONFIG_DIR` in `.envrc.private`.

2. **Access token.** In Home Assistant, your profile → Security → Long-lived access tokens
   → Create token. Then `just hass-setup` and paste it.

3. **Adopt the current configuration.**

    ```sh
    just hass-pull
    ```

    This copies haos's `configuration.yaml` (and its `packages/` and `dashboards/`, if it
    has them) into `homeassistant/home/config/`, and encrypts its `secrets.yaml` into
    `homeassistant/home/secrets.sops.yaml`. Each part is adopted once: a part the repo already
    has is skipped, so running it again later only picks up what's missing. Read
    `configuration.yaml` before committing: any password or token written inline moves to
    the secrets file, referenced with `!secret`. Lines that `!include` UI-managed files
    (`automations.yaml` and the like) stay as they are.

4. **Load packages and dashboards.** Add to `homeassistant/home/config/configuration.yaml`,
   merging into the `homeassistant:` and `lovelace:` keys if it already has them:

    ```yaml
    homeassistant:
      packages: !include_dir_named packages

    lovelace:
      dashboards:
        dashboard-home:
          mode: yaml
          title: Home
          icon: mdi:home-city-outline
          show_in_sidebar: true
          filename: dashboards/home.yaml
    ```

5. **First deploy**, with a restart, since it adds packages and a dashboard:

    ```sh
    just hass-deploy restart
    ```

## Dashboards

A dashboard registered with `mode: yaml` is read from its file and is read-only in the UI.
To write a card, build it on a scratch dashboard in the UI, open ⋮ → Edit → Show code
editor, and copy the YAML into the dashboard's file. Dashboards made in the UI stay in
`.storage/` and are left alone.

The Home dashboard (`dashboards/home.yaml`) is everyone's default: set once in Settings →
Dashboards, ⋮ on Home → Set as default, which Home Assistant keeps in `.storage/`. The
built-in Overview can't be deleted; it is hidden from each user's sidebar in their
profile instead.

Custom cards installed through HACS register their own resources, from the UI, as before.

## Other instances

Each folder under `homeassistant/` is one Home Assistant instance, with the same layout
as `home/`: a `config/` folder and, optionally, a `secrets.sops.yaml` (encrypted for the
same keys as home's, through `.sops.yaml`'s `homeassistant/[^/]+/` rule). Its name is the
last argument of every recipe, and picks its settings, all named `HASS_<NAME>_…`
(`HASS_PARENTS_…` for `parents`, say):

| Variable                 | Where            | What                                                       |
| ------------------------ | ---------------- | ---------------------------------------------------------- |
| `HASS_<NAME>_URL`        | `.envrc`         | Its URL, for the REST API (a Tailscale name works)         |
| `HASS_<NAME>_SSH`        | `.envrc`         | `root@<host>` of its Terminal & SSH add-on; required        |
| `HASS_<NAME>_TOKEN`      | `.envrc.private` | Its long-lived access token: `just hass-setup <name>`      |
| `HASS_<NAME>_CONFIG_DIR` | `.envrc.private` | Only if not `/homeassistant`                               |

`home` keeps the original, unprefixed names (`HASS_URL`, `HASS_TOKEN`, `HASS_SSH`,
`HASS_CONFIG_DIR`), and is the only instance with a default SSH target. Instance names
are lowercase letters, digits and `_`, since they become part of variable names.

To add one, follow [First-time setup](#first-time-setup) with the name as the last
argument: set the two `.envrc` variables, then `just hass-setup <name>`,
`just hass-pull <name>` (which creates the folder), and `just hass-deploy restart <name>`.
