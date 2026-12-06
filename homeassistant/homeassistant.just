# Home Assistant's configuration, kept in homeassistant/config/ and pushed to the haos
# VM. See docs/operations/home-assistant.md, and scripts/hass-sync.sh for the details.

# Store a Home Assistant long-lived access token for the hass-* recipes in .envrc.private
hass-setup:
  scripts/set-private-var.sh HASS_TOKEN

# Adopt what haos has into the repo, once per part: configuration.yaml (with packages/, dashboards/), and secrets.yaml into homeassistant/secrets.sops.yaml
hass-pull:
  scripts/hass-sync.sh pull

# Show what `hass-deploy` would change on haos
hass-diff:
  scripts/hass-sync.sh diff

# Push homeassistant/config to haos, check it, then reload YAML (or `restart`); restores the previous files if the check fails
hass-deploy action="reload":
  scripts/hass-sync.sh deploy {{action}}
