#!/bin/sh
# Points qBittorrent at the port ProtonVPN forwards. gluetun runs this, from its own
# container, as VPN_PORT_FORWARDING_UP_COMMAND with the port and the tunnel's
# interface, and as VPN_PORT_FORWARDING_DOWN_COMMAND with `0 lo`. That down call is
# what gluetun's wiki prescribes: qBittorrent only listens on a forwarded port again
# after a reconnect if the port is reset in between.
#
# 127.0.0.1 is qBittorrent itself: the two share the vpn container's network
# namespace, and qBittorrent asks no login from localhost (qBittorrent.conf). wget
# retries while qBittorrent is still starting, which it often is when the tunnel
# comes up.
#
# Usage: qbittorrent-port.sh <port> <interface>
set -eu
# wget reports to stderr, even on success, and gluetun logs a command's stderr as ERROR.
exec 2>&1
wget -O- -nv --retry-connrefused --tries=30 --waitretry=5 \
  --post-data "json={\"listen_port\":$1,\"current_network_interface\":\"$2\",\"random_port\":false,\"upnp\":false}" \
  http://127.0.0.1:8090/api/v2/app/setPreferences
