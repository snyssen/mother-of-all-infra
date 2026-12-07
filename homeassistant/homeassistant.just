# Home Assistant's configuration, kept in homeassistant/<instance>/config/ and pushed to
# that instance. `instance` is a folder under homeassistant/, and always the optional
# last argument: `home` (the haos VM) when left out. See docs/operations/home-assistant.md,
# and scripts/hass-sync.sh for the details.

# Store an instance's Home Assistant long-lived access token for the hass-* recipes in .envrc.private
hass-setup instance="home":
  scripts/hass-sync.sh {{instance}} setup

# Adopt what an instance has into the repo, once per part: configuration.yaml (with packages/, dashboards/), and secrets.yaml into homeassistant/<instance>/secrets.sops.yaml
hass-pull instance="home":
  scripts/hass-sync.sh {{instance}} pull

# Show what `hass-deploy` would change on an instance
hass-diff instance="home":
  scripts/hass-sync.sh {{instance}} diff

# Push homeassistant/<instance>/config, check it, then reload YAML (or `restart`); restores the previous files if the check fails
hass-deploy action="reload" instance="home":
  scripts/hass-sync.sh {{instance}} deploy {{action}}
