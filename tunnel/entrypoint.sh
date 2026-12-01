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
# The profile is {"exit": {"ipv4": …, "ipv6": …}} plus one of two things (the
# tunnel has IPv6 only when the profile names the exit's IPv6 address):
# "outbound", a sing-box outbound to one server (shared/outbound-types), or
# "endpoint", a WireGuard interface with one peer that is the exit
# (shared/endpoint-types). Either is taken as the user wrote it, under the
# one tag the config refers to. So nothing but a server of the user's own can
# become the exit.
#
# DNS is hijacked at the TUN and resolved over DoH through the tunnel; in
# sing-box's current DNS format a server goes direct unless "detour" is set.
# The resolver is the profile's to choose (dns.server, 1.1.1.1 without it),
# and the rule-sets of dns.block are what gets no answer.
#
# With AVS_SOCKS=1 (the tunnel of `avs login`) a SOCKS inbound is added,
# reachable only through the published port, for the browser step of a sign-in.
# Its connections are ordinary sockets of sing-box's user, so they leave
# through the tunnel like any other.
#
# The container starts as root with only NET_ADMIN and NET_RAW: enough for the
# firewall, not enough to read anything of the user's. sing-box itself then
# runs as its own user, with those two capabilities kept as ambient ones.
#
#   entrypoint.sh            start the tunnel (the container's entry point)
#   entrypoint.sh --check    validate the profile from stdin (or AVS_PROFILE)
#                            and the config it renders to; no root, no network
# `local` is not POSIX, but ash and dash, the shells of the images, have it.
# shellcheck disable=SC3043
set -eu
umask 077

PROFILE="${AVS_PROFILE:-/run/secrets/tunnel_profile}"
OUT="${AVS_CONFIG:-/run/avs/sing-box.json}"
SB_UID="${AVS_SINGBOX_UID:-590}"
SB_GID="${AVS_SINGBOX_GID:-590}"
CAPS="+net_admin,+net_raw"
IPT=/usr/local/bin/avs-iptables
SETPRIV=/bin/setpriv
LOG_LEVEL="${AVS_LOG_LEVEL:-warn}"
TYPES=/usr/local/lib/avs/outbound-types
SOCKS="${AVS_SOCKS:-0}"
SOCKS_PEER="${AVS_SOCKS_PEER:-}"
socks_inbound=""
ENDPOINT_TYPES=/usr/local/lib/avs/endpoint-types

# ---- the profile ------------------------------------------------------------
# Prints what is wrong with the profile, or nothing.
profile_problem() {
  local kind type list
  jq -e . "$PROFILE" >/dev/null 2>&1 || { echo "the profile is not JSON"; return 0; }
  if jq -e 'has("outbound") and has("endpoint")' "$PROFILE" >/dev/null 2>&1; then
    echo "the profile has both an outbound and an endpoint: one of them is the exit"; return 0
  fi
  if jq -e 'has("outbound")' "$PROFILE" >/dev/null 2>&1; then kind=outbound; list="$TYPES"
  elif jq -e 'has("endpoint")' "$PROFILE" >/dev/null 2>&1; then kind=endpoint; list="$ENDPOINT_TYPES"
  else echo "the profile has neither an outbound nor an endpoint"; return 0; fi
  type="$(jq -r ".$kind.type // \"\"" "$PROFILE")"
  grep -qx -- "$type" "$list" || { echo "the $kind type of the profile is missing, or not one of the single-server kinds"; return 0; }
  if [ "$kind" = outbound ]; then
    jq -e '.outbound | (.server | type == "string" and length > 0) and (.server_port | type == "number" and . > 0 and . < 65536)' \
      "$PROFILE" >/dev/null 2>&1 || echo "the outbound of the profile needs a server and a server_port"
  else
    jq -e '.endpoint | (.address | type == "array" and length > 0) and (.peers | type == "array" and length > 0) and (.peers[0].address | type == "string" and length > 0) and (.peers[0].port | type == "number" and . > 0 and . < 65536)' \
      "$PROFILE" >/dev/null 2>&1 || echo "the endpoint of the profile needs an address, and a first peer with an address and a port"
  fi
  # The resolver is the profile's to choose (dns): a server, a name for TLS, a
  # port, a path, and rule-sets whose names get no answer. All optional but the
  # server; none, and names are resolved at 1.1.1.1 as before.
  if jq -e 'has("dns")' "$PROFILE" >/dev/null 2>&1; then
    jq -e '.dns | type == "object" and (.server | type == "string" and length > 0)
      and ((.name // "") | type == "string")
      and ((.port // 443) | type == "number" and . > 0 and . < 65536)
      and ((.path // "/") | type == "string" and startswith("/"))
      and ((.block // []) | type == "array" and all(.[]; type == "string" and test("^https?://")))' \
      "$PROFILE" >/dev/null 2>&1 || echo "the dns of the profile needs a server; a name that is a string, a port, a path that starts with a slash, and block, a list of URLs"
  fi
}

# The config: the outbound or the endpoint under the one tag everything refers
# to. With an endpoint, the only outbound is "block", so that sing-box adds no
# implicit direct one. And an exit without an IPv6 address gets no IPv6
# address of its own: the TUN would otherwise accept a connection to an IPv6
# address and then have nowhere to send it, and the application would wait for
# a timeout instead of falling back to IPv4 at once.
render() { # FILE
  local outbounds endpoints tun_address dns_server dns_rules rule_sets
  # The resolver over DoH through the tunnel: the profile's dns (validated
  # above), 1.1.1.1 without it. What the rule-sets of dns.block list gets no
  # answer at all; they are fetched through the exit, as everything is.
  dns_server="$(jq -c '.dns // {} | { type: "https", tag: "doh", server: (.server // "1.1.1.1"), detour: "exit" }
    + (if .port then { server_port: .port } else {} end)
    + (if .path then { path: .path } else {} end)
    + (if .name then { tls: { server_name: .name } } else {} end)' "$PROFILE")"
  if [ "$(jq -r '(.dns.block // []) | length' "$PROFILE")" -gt 0 ]; then
    dns_rules="$(jq -c '{ rule_set: [ .dns.block | to_entries[] | "blocked" + (.key | tostring) ], action: "predefined", rcode: "NXDOMAIN" } | [ . ]' "$PROFILE")"
    rule_sets="$(jq -c '[ .dns.block | to_entries[] | { type: "remote", tag: ("blocked" + (.key | tostring)), url: .value, download_detour: "exit" } ]' "$PROFILE")"
  else
    dns_rules='[]'
    rule_sets='[]'
  fi
  if [ -n "$(jq -r '.exit.ipv6 // ""' "$PROFILE")" ]; then
    tun_address='[ "172.19.0.1/30", "fdfe:dcba:9876::1/126" ]'
  else
    # Only the families of the addresses are routed: with no IPv6 address,
    # there is no IPv6 route, and a connection to an IPv6 address fails at once.
    tun_address='[ "172.19.0.1/30" ]'
  fi
  if jq -e 'has("endpoint")' "$PROFILE" >/dev/null 2>&1; then
    outbounds='[{ "type": "block", "tag": "block" }]'
    endpoints="[$(jq -c '.endpoint + {tag: "exit"}' "$PROFILE")]"
  else
    outbounds="[$(jq -c '.outbound + {tag: "exit"}' "$PROFILE")]"
    endpoints='[]'
  fi
  cat > "$1" <<EOF
{
  "log": { "level": "$LOG_LEVEL", "timestamp": true },
  "dns": {
    "servers": [
      $dns_server
    ],
    "rules": $dns_rules
  },
  "inbounds": [
    $socks_inbound
    {
      "type": "tun",
      "tag": "tun-in",
      "address": $tun_address,
      "auto_route": true,
      "strict_route": true
    }
  ],
  "outbounds": $outbounds,
  "endpoints": $endpoints,
  "route": {
    "rule_set": $rule_sets,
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
}

# The complaint names fields, but a value may be in it: mask every quoted
# string and every long token before it reaches the log.
check_config() { # FILE
  if sing-box check -c "$1" >/dev/null 2>"$1.check"; then rm -f "$1.check"; return 0; fi
  sed -E -e 's/"[^"]*"/"…"/g' -e 's/[A-Za-z0-9+/=_-]{16,}/<masked>/g' "$1.check" | head -n 5 >&2
  rm -f "$1.check"
  return 1
}

# ---- --check: a profile validated on its own --------------------------------
if [ "${1:-}" = "--check" ]; then
  umask 077
  STDIN_COPY=""
  trap 'rm -f "$OUT"; [ -z "$STDIN_COPY" ] || rm -f "$STDIN_COPY"' EXIT
  if [ -n "${AVS_PROFILE:-}" ]; then PROFILE="$AVS_PROFILE"; else STDIN_COPY="$(mktemp)"; cat > "$STDIN_COPY"; PROFILE="$STDIN_COPY"; fi
  [ -r "$TYPES" ] && [ -r "$ENDPOINT_TYPES" ] || { echo "tunnel: the lists of kinds are missing" >&2; exit 78; }
  [ -s "$PROFILE" ] || { echo "tunnel: --check reads the profile from stdin, or from the file in AVS_PROFILE" >&2; exit 78; }
  if problem="$(profile_problem)" && [ -n "$problem" ]; then
    echo "tunnel: $problem" >&2; exit 78
  fi
  OUT="$(mktemp)"
  render "$OUT"
  if check_config "$OUT"; then
    echo "tunnel: the profile renders to a config sing-box accepts"
    exit 0
  fi
  exit 78
fi

# ---- the tunnel -------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || { echo "tunnel: must start as root to install the firewall" >&2; exit 78; }
[ -x /usr/local/bin/sing-box ] || { echo "tunnel: sing-box is not installed" >&2; exit 78; }
[ -r "$TYPES" ] && [ -r "$ENDPOINT_TYPES" ] || { echo "tunnel: the lists of kinds are missing" >&2; exit 78; }
mkdir -p /run/avs
chmod 755 /run/avs

# Which backend of iptables the kernel answers, for each family: the wrapper
# tries the legacy one, then the nftables one, and records what worked.
ipt()  { "$IPT" "$@"; }
ip6t() { "$IPT" -6 "$@"; }
ipt -w 5 -t filter -L -n >/dev/null 2>&1 || true
ip6t -w 5 -t filter -L -n >/dev/null 2>&1 || true
answers() { grep -qx -e legacy -e nft "/run/avs/iptables$1-backend" 2>/dev/null; }
if ! { answers 4 && answers 6; }; then
  echo "tunnel: neither backend of iptables answers in this kernel: the host needs its netfilter modules (xt_owner, xt_conntrack, ip_tables or nf_tables) loaded or loadable" >&2
  exit 78
fi

# Only flows that start here are judged by their owner: a connection that is
# not allowed to begin never gets a reply, so every later packet of it is NEW
# as well. Packets without a full socket, the acknowledgements and resets the
# kernel sends for sing-box's own closed connections, are left alone.
rule() { # iptables-command -I | -C
  if [ "$2" = "-I" ]; then
    "$1" -w 5 -I OUTPUT 1 -o eth0 -m owner ! --uid-owner "$SB_UID" -m conntrack --ctstate NEW -j DROP
  else
    "$1" -w 5 -C OUTPUT -o eth0 -m owner ! --uid-owner "$SB_UID" -m conntrack --ctstate NEW -j DROP
  fi
}
if ! { rule ipt -I && rule ip6t -I && rule ipt -C && rule ip6t -C; }; then
  echo "tunnel: cannot install the firewall rule on eth0" >&2
  exit 78
fi

# ---- the sign-in proxy, only for the tunnel of `avs login` -------------------
if [ "$SOCKS" = 1 ]; then
  # The published port arrives through the Docker gateway, which is this
  # container's default gateway. Every other source (other containers of the
  # stock bridge, for one) is dropped.
  SOCKS_PEER="${AVS_SOCKS_PEER:-$(ip -4 route show default 2>/dev/null | awk 'NR == 1 { print $3 }')}"
  [ -n "$SOCKS_PEER" ] || { echo "tunnel: cannot find the gateway for the sign-in proxy rule" >&2; exit 78; }
  if ! { "$IPT" -w 5 -I INPUT 1 -p tcp --dport 1080 ! -s "$SOCKS_PEER" -j DROP \
         && "$IPT" -w 5 -C INPUT -p tcp --dport 1080 ! -s "$SOCKS_PEER" -j DROP; }; then
    echo "tunnel: cannot restrict the sign-in proxy to the gateway" >&2
    exit 78
  fi
  socks_inbound='{ "type": "socks", "tag": "socks-in", "listen": "0.0.0.0", "listen_port": 1080 },'
fi

[ -r "$PROFILE" ] || { echo "tunnel: profile $PROFILE is missing" >&2; exit 78; }
if problem="$(profile_problem)" && [ -n "$problem" ]; then
  echo "tunnel: $problem" >&2
  exit 78
fi

render "$OUT"
check_config "$OUT" || { echo "tunnel: the rendered config did not pass 'sing-box check':" >&2; exit 78; }
# sing-box runs as another user, so the config must be readable by it; the
# only processes in this container are sing-box and Docker's healthcheck.
chmod 644 "$OUT"

echo "tunnel: firewall up, config ok, starting sing-box as uid $SB_UID"
exec "$SETPRIV" --reuid="$SB_UID" --regid="$SB_GID" --clear-groups \
  --bounding-set=-all,+net_admin,+net_raw \
  --inh-caps="$CAPS" --ambient-caps="$CAPS" -- /usr/local/bin/sing-box run -c "$OUT"
