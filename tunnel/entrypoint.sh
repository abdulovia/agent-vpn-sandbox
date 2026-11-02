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

# ---- config -----------------------------------------------------------------
[ -r "$PROFILE" ] || { echo "tunnel: profile $PROFILE is missing" >&2; exit 78; }

# The profile is the JSON with the fields of the exit server: server, port,
# uuid, sni, publicKey, shortId, fingerprint, flow, serverIpv6. Every field is
# validated by shape, so nothing untrusted reaches the config.
field()  { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" "$PROFILE" | head -n 1; }
number() { sed -n "s/.*\"$1\":\([0-9][0-9]*\).*/\1/p" "$PROFILE" | head -n 1; }
require() { # NAME VALUE REGEX
  printf '%s' "$2" | grep -Eq "$3" || {
    echo "tunnel: field \"$1\" of the profile is missing or malformed" >&2; exit 78
  }
}

server=$(field server)
port=$(number port)
uuid=$(field uuid)
sni=$(field sni)
pubkey=$(field publicKey)
shortid=$(field shortId)
fingerprint=$(field fingerprint)
flow=$(field flow)

require server      "$server"      '^[0-9]{1,3}(\.[0-9]{1,3}){3}$|^[0-9a-fA-F:]+$'
require port        "$port"        '^[0-9]{1,5}$'
require uuid        "$uuid"        '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
require sni         "$sni"         '^[A-Za-z0-9.-]+$'
require publicKey   "$pubkey"      '^[A-Za-z0-9_-]{43}$'
require shortId     "$shortid"     '^([0-9a-fA-F]{2}){1,8}$'
require fingerprint "$fingerprint" '^[a-z0-9]+$'
case "$flow" in
  "")               flow_json="" ;;
  xtls-rprx-vision) flow_json='"flow": "xtls-rprx-vision",' ;;
  *) echo "tunnel: flow in the profile is not supported" >&2; exit 78 ;;
esac

cat > "$OUT" <<EOF
{
  "log": { "level": "warn", "timestamp": true },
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
    {
      "type": "vless",
      "tag": "exit",
      "server": "$server",
      "server_port": $port,
      "uuid": "$uuid",
      ${flow_json}
      "tls": {
        "enabled": true,
        "server_name": "$sni",
        "utls": { "enabled": true, "fingerprint": "$fingerprint" },
        "reality": { "enabled": true, "public_key": "$pubkey", "short_id": "$shortid" }
      }
    }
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
  # Mask anything that could be a credential before it reaches the log.
  sed -e 's/[0-9a-fA-F]\{8\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{12\}/<uuid>/g' \
      -e 's/[A-Za-z0-9_-]\{43\}/<key>/g' "$OUT.check" | head -n 5 >&2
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
