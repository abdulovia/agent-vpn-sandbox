#!/bin/sh
# The exit server of the tests: a WireGuard peer with NAT, and an echo server
# that answers the address a request came from. It runs as root on a Linux
# host, or inside a container with NET_ADMIN (Docker Desktop). Nothing here is
# part of the product: it is what makes an exit verifiable without a real one.
#
# The echo server sees the client before NAT. Traffic that went through the
# WireGuard peer shows the tunnel's inside address (10.99.0.2); traffic that
# found its own way out shows something else, and fails the exit check.
#
#   WG_CLIENT_PUB=<base64> wg-peer.sh up    prints the server's public key, the
#                                             one line it writes to stdout
#   wg-peer.sh down
# shellcheck disable=SC3043
set -eu

WG_INSIDE=10.99.0.1/24      # the peer's own address; the tunnel's is 10.99.0.2
WG_CLIENT=10.99.0.2/32
WG_PORT=51820
ECHO_PORT=8080
HERE="$(cd "$(dirname "$0")" && pwd)"

command -v wg >/dev/null 2>&1 || {
  if command -v apk >/dev/null 2>&1; then
    apk add --no-cache wireguard-tools iptables
  elif command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
    apt-get update -qq >&2
    apt-get install -y -qq wireguard-tools iptables >&2
  else
    echo "wg-peer: wireguard-tools is needed" >&2
    exit 1
  fi
}

fail() { echo "wg-peer: $*" >&2; exit 1; }

up() {
  [ -n "${WG_CLIENT_PUB:-}" ] || fail "WG_CLIENT_PUB is needed"
  # The private key goes to wg through a pipe, never through a file: Ubuntu
  # confines wg with AppArmor and refuses it a key under /tmp, as root or not.
  server_priv="$(wg genkey)"
  server_pub="$(printf '%s\n' "$server_priv" | wg pubkey)"
  ip link add dev wg0 type wireguard 2>&2 || fail "cannot create wg0: has the kernel the wireguard module?"
  ip address add "$WG_INSIDE" dev wg0
  printf '%s\n' "$server_priv" | wg set wg0 private-key /dev/stdin listen-port "$WG_PORT" peer "$WG_CLIENT_PUB" allowed-ips "$WG_CLIENT" 2>&2 || fail "cannot configure wg0"
  ip link set mtu 1420 up dev wg0
  # The internet behind the peer, as any exit server has it.
  sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
  wan="$(ip -4 route show default | awk 'NR == 1 { print $5 }')"
  [ -n "$wan" ] || fail "no default route to share"
  # Docker, where it runs, sets the FORWARD policy to DROP: the tunnel's own
  # packets must be let through, both ways.
  iptables -w 5 -I FORWARD 1 -i wg0 -o "$wan" -j ACCEPT 2>&2 || fail "cannot let the tunnel's packets be forwarded (FORWARD)"
  iptables -w 5 -I FORWARD 1 -i "$wan" -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>&2 || true
  iptables -w 5 -t nat -A POSTROUTING -s 10.99.0.0/24 -o "$wan" -j MASQUERADE 2>&2 || fail "cannot share the default route (MASQUERADE)"
  # The echo server: the address the request came from, as text.
  python3 "$HERE/echo.py" "$ECHO_PORT" >/dev/null 2>&1 &
  echo "$server_pub"
}

down() {
  pkill -f "echo.py $ECHO_PORT" 2>/dev/null || true
  while iptables -w 5 -D FORWARD -i wg0 -j ACCEPT 2>/dev/null; do :; done
  while iptables -w 5 -D FORWARD -o wg0 -j ACCEPT 2>/dev/null; do :; done
  while iptables -w 5 -t nat -D POSTROUTING -s 10.99.0.0/24 -j MASQUERADE 2>/dev/null; do :; done
  ip link del dev wg0 2>/dev/null || true
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  *) echo "usage: wg-peer.sh up | down" >&2; exit 2 ;;
esac
