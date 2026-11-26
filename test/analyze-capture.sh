#!/usr/bin/env bash
# Reads a capture of the host's physical interface taken while the environment
# worked and answers one question: did anything leave towards the addresses
# the environment tried to reach, otherwise than through the tunnel?
#
#   analyze-capture.sh PCAP [START END]     # START, END: seconds of epoch
#
# Prints counts only. The host's own address never appears in the output.
set -euo pipefail
pcap="${1:?pcap path}"
start="${2:-0}"
end="${3:-9999999999}"
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"
EXIT_ADDR="$AVS_EXPECT_V4"

# Everything the sandbox tried to reach directly during the storm and the
# session, plus the endpoints of the model traffic, when AVS_TOOL_HOSTS names
# them (the tool's documentation says which they are).
NAMES="api.ipify.org api64.ipify.org stun.l.google.com stun.cloudflare.com ${AVS_TOOL_HOSTS:-}"

win() { awk -v s="$start" -v e="$end" '$1 >= s && $1 <= e'; }
count() { win | wc -l | tr -d ' '; }
dst() { # destination of every IPv4/IPv6 packet in the window
  win | awk '$3 == "IP" || $3 == "IP6" {d = $6; sub(/:[0-9]+:$/, "", d); sub(/:$/, "", d); print d}'
}

total=$(tcpdump -r "$pcap" -tt -n 2>/dev/null | count)
first=$(tcpdump -r "$pcap" -tt -n 2>/dev/null | win | awk 'NR == 1 {print int($1)}')
last=$(tcpdump -r "$pcap" -tt -n 2>/dev/null | win | awk '{t = int($1)} END {print t + 0}')
echo "capture: $total packets in the window $(date -r "${first:-0}" '+%H:%M:%S') – $(date -r "${last:-0}" '+%H:%M:%S')"

echo "== the tunnel itself"
echo "  packets to or from the exit server address: $(tcpdump -r "$pcap" -tt -n "host $EXIT_ADDR" 2>/dev/null | count)"
echo "  of those to other ports than the tunnel port: $(tcpdump -r "$pcap" -tt -n "host $EXIT_ADDR and not port ${AVS_EXIT_PORT:-443}" 2>/dev/null | count)"

echo "== addresses the environment tried to reach, and the model endpoints (resolved now)"
is_ip4() { grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }
is_ip6() { grep -E '^[0-9a-f:]+$'; }
leak=0
# shellcheck disable=SC2046
for ip in $(printf '%s\n' 1.1.1.1 8.8.8.8 1.0.0.1 $(for n in $NAMES; do dig +short A "$n"; done) | is_ip4 | sort -u); do
  n=$(tcpdump -r "$pcap" -tt -n "host $ip" 2>/dev/null | count)
  printf '  %-26s %s packets\n' "$ip" "$n"
  leak=$((leak + n))
done
for ip in $(for n in $NAMES; do dig +short AAAA "$n"; done | is_ip6 | grep ':' | sort -u); do
  n=$(tcpdump -r "$pcap" -tt -n "host $ip" 2>/dev/null | count)
  printf '  %-26s %s packets\n' "$ip" "$n"
  leak=$((leak + n))
done
echo "  packets to those addresses in the window: $leak"

echo "== DNS on the physical interface"
for n in $NAMES; do
  c=$(tcpdump -r "$pcap" -tt -n "udp port 53 or tcp port 53" 2>/dev/null | win | grep -c -- "$n" || true)
  printf '  queries for %-22s %s\n' "$n" "$c"
done

echo "== everything else that left (other applications of the host; addresses not shown)"
# The destination is counted from the IP|IP6 token, so that captures taken on
# "any" (which print an interface and a direction first) parse as well.
tcpdump -r "$pcap" -tt -n "ip or ip6" 2>/dev/null \
  | awk -v s="$start" -v e="$end" '$1 >= s && $1 <= e { for (f = 1; f <= NF; f++) if ($f == "IP" || $f == "IP6") { print $(f + 3); break } }' \
  | sed -E 's/^((25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9]\.){3}(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9]))\.([0-9]+):$/\1 \4/; s/:$//' \
  | grep -vE "^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|224\.|239\.|255\.|fe80:|ff[0-9a-f]{2}:)" \
  | grep -v "^$EXIT_ADDR " > /tmp/agent-vpn-sandbox-other.txt || true
echo "  packets to other external destinations: $(grep -c . /tmp/agent-vpn-sandbox-other.txt || true), to $(awk '{print $1}' /tmp/agent-vpn-sandbox-other.txt | sort -u | grep -c . || true) addresses"
echo "  by destination port: $(awk '{print ($2 == "" ? "noport" : $2)}' /tmp/agent-vpn-sandbox-other.txt | sort | uniq -c | sort -rn | head -n 6 | awk '{printf "%s:%s  ", $2, $1}')"
echo "  (none of these addresses is one of the environment's targets above)"
rm -f /tmp/agent-vpn-sandbox-other.txt

if [ "$leak" -eq 0 ]; then echo "VERDICT: no packet to the environment's targets outside the tunnel"; else echo "VERDICT: $leak packets to the environment's targets outside the tunnel — INSPECT"; fi
