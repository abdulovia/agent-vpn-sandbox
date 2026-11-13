#!/bin/sh
# agent-vpn-sandbox tunnel: firewall, then sing-box, in the one network
# namespace this container owns. Both the profile and the rendered config are
# secrets and are never printed.
#
# Two things keep every other process in this namespace inside the tunnel:
#
#   routing   auto_route sends every unbound packet into tun0; strict_route
#             keeps ICMP there too;
#   firewall  an unprivileged process can still bind its socket to eth0
#             (SO_BINDTODEVICE, or bind() to eth0's address) and leave the TUN,
#             which is exactly how sing-box reaches the exit server. So the
#             OUTPUT chain drops everything leaving eth0 that does not come
#             from sing-box's own user. The rule goes in first; if it cannot be
#             installed, nothing else starts.
#
# The profile is {"exit": {"ipv4": …, "ipv6": …}, "outbound": {one sing-box
# outbound}}. The outbound is taken as the user wrote it, with three limits:
# its type is one of the single-server kinds (shared/outbound-types), its tag
# is fixed, and it names a server and a port. So nothing but a server of the
# user's own can become the exit.
#
# DNS is hijacked at the TUN and resolved over DoH through the tunnel; in
# sing-box's current DNS format a server goes direct unless "detour" is set.
#
# The container starts as root with only NET_ADMIN and NET_RAW: enough for the
# firewall, not enough to read anything of the user's. sing-box itself then
# runs as its own user, with those two capabilities kept as ambient ones.
set -eu
umask 077

PROFILE="${AVS_PROFILE:-/run/secrets/tunnel_profile}"
OUT="${AVS_CONFIG:-/run/avs/sing-box.json}"
SB_UID="${AVS_SINGBOX_UID:-590}"
SB_GID="${AVS_SINGBOX_GID:-590}"
CAPS="+net_admin,+net_raw"
IPT=/usr/sbin/iptables-legacy
IPT6=/usr/sbin/ip6tables-legacy
SETPRIV=/bin/setpriv
LOG_LEVEL="${AVS_LOG_LEVEL:-warn}"
TYPES=/usr/local/lib/avs/outbound-types

[ "$(id -u)" -eq 0 ] || { echo "tunnel: must start as root to install the firewall" >&2; exit 78; }
[ -x /usr/local/bin/sing-box ] || { echo "tunnel: sing-box is not installed" >&2; exit 78; }
mkdir -p /run/avs
chmod 755 /run/avs

# ---- firewall ---------------------------------------------------------------
# Only flows that start here are judged by their owner: a connection that is
# not allowed to begin never gets a reply, so every later packet of it is NEW
# as well. Packets without a full socket, the acknowledgements and resets the
# kernel sends for sing-box's own closed connections, are left alone.
rule() { # iptables-binary -I | -C
  if [ "$2" = "-I" ]; then
    "$1" -w 5 -I OUTPUT 1 -o eth0 -m owner ! --uid-owner "$SB_UID" -m conntrack --ctstate NEW -j DROP
  else
    "$1" -w 5 -C OUTPUT -o eth0 -m owner ! --uid-owner "$SB_UID" -m conntrack --ctstate NEW -j DROP
  fi
}
if ! { rule "$IPT" -I && rule "$IPT6" -I && rule "$IPT" -C && rule "$IPT6" -C; }; then
  echo "tunnel: cannot install the firewall rule on eth0" >&2
  exit 78
fi

# ---- the profile ------------------------------------------------------------
[ -r "$PROFILE" ] || { echo "tunnel: profile $PROFILE is missing" >&2; exit 78; }
[ -r "$TYPES" ] || { echo "tunnel: $TYPES is missing" >&2; exit 78; }
jq -e . "$PROFILE" >/dev/null 2>&1 || { echo "tunnel: the profile is not JSON" >&2; exit 78; }

type="$(jq -r '.outbound.type // ""' "$PROFILE")"
if ! grep -qx -- "$type" "$TYPES"; then
  echo "tunnel: the outbound type of the profile is missing, or not one of the single-server kinds" >&2
  exit 78
fi
if ! jq -e '.outbound | (.server | type == "string" and length > 0) and (.server_port | type == "number" and . > 0 and . < 65536)' \
    "$PROFILE" >/dev/null 2>&1; then
  echo "tunnel: the outbound of the profile needs a server and a server_port" >&2
  exit 78
fi
# The outbound as the user wrote it, under the one tag the config refers to.
outbound="$(jq -c '.outbound + {tag: "exit"}' "$PROFILE")"

# ---- the config -------------------------------------------------------------
cat > "$OUT" <<EOF
{
  "log": { "level": "$LOG_LEVEL", "timestamp": true },
  "dns": {
    "servers": [
      { "type": "https", "tag": "doh", "server": "1.1.1.1", "detour": "exit" }
    ]
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "address": [ "172.19.0.1/30", "fdfe:dcba:9876::1/126" ],
      "auto_route": true,
      "strict_route": true
    }
  ],
  "outbounds": [
    $outbound
  ],
  "route": {
    "rules": [
      { "action": "sniff" },
      { "protocol": "dns", "action": "hijack-dns" },
      { "port": 53, "action": "hijack-dns" }
    ],
    "final": "exit",
    "auto_detect_interface": true
  }
}
EOF

if ! sing-box check -c "$OUT" >/dev/null 2>"$OUT.check"; then
  echo "tunnel: the rendered config did not pass 'sing-box check':" >&2
  # The complaint names fields, but a value may be in it: mask every quoted
  # string and every long token before it reaches the log.
  sed -E -e 's/"[^"]*"/"…"/g' -e 's/[A-Za-z0-9+/=_-]{16,}/<masked>/g' "$OUT.check" | head -n 5 >&2
  rm -f "$OUT.check"
  exit 78
fi
rm -f "$OUT.check"
# sing-box runs as another user, so the config must be readable by it; the
# only processes in this container are sing-box and Docker's healthcheck.
chmod 644 "$OUT"

echo "tunnel: firewall up, config ok, starting sing-box as uid $SB_UID"
exec "$SETPRIV" --reuid="$SB_UID" --regid="$SB_GID" --clear-groups \
  --bounding-set=-all,+net_admin,+net_raw \
  --inh-caps="$CAPS" --ambient-caps="$CAPS" -- /usr/local/bin/sing-box run -c "$OUT"
