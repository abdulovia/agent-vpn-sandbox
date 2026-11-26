#!/usr/bin/env bash
# Evidence from outside: a canary on the exit server.
#   test/canary.py runs on the exit server and counts everything that reaches
#   it, and from where. A baseline sent straight from the host proves the
#   canary sees the host's own address; then the sandbox sends its payloads
#   through the tunnel, and nothing of that may arrive from any address other
#   than the exit server's own. A capture on the exit server shows the agent's
#   requests leaving from there. Afterwards the exit server is compared with
#   its state before the test.
#
# Needs test/lib/exit.sh (a temporary SSH key for the exit server and the
#   fingerprint of its host key, in avs.env), the exit profile, and no account.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"
source "$(dirname "${BASH_SOURCE[0]}")/lib/exit.sh"

PORT=39117
DIR=/tmp/agent-vpn-sandbox-canary
log() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*"; }

exit_services() { # the state of what must stay untouched
  exit_ssh 'bash -s' <<'EOF'
echo "  running services: $(systemctl list-units --type=service --state=running --no-legend | awk '{print $1}' | grep -iE 'xray|amnezia|fail2ban|docker|ssh|zcode' | sort | tr '\n' ' ')"
echo "  containers: $(docker ps --format '{{.Names}}:{{.Status}}' | sed -E 's/Up [0-9]+ (seconds|minutes|hours)/Up N h/' | sort | tr '\n' ' ')"
echo "  listening on 22245 (the ZCode server): $(ss -ltn | grep -c ':22245 ')"
echo "  fail2ban sshd: $(fail2ban-client status sshd 2>/dev/null | grep 'Currently banned' | tr -s ' ')"
EOF
}

exit_cleanup() {
  exit_ssh 'systemctl stop agent-vpn-sandbox-canary agent-vpn-sandbox-tcpdump 2>/dev/null; systemctl reset-failed agent-vpn-sandbox-canary agent-vpn-sandbox-tcpdump 2>/dev/null; rm -rf /tmp/agent-vpn-sandbox-canary; true' >/dev/null 2>&1 || true
}

finish() {
  exit_cleanup
  sb_teardown
}
trap finish EXIT

log "== the exit server before the test"
exit_services | tee /tmp/agent-vpn-sandbox-services-before.txt

log "== canary and capture on the exit server"
exit_ssh "mkdir -p $DIR && chmod 700 $DIR"
exit_ssh "cat > $DIR/canary.py" < "$AVS_ROOT/test/canary.py"
exit_ssh "bash -s" <<EOF
set -eu
date '+%Y-%m-%d %H:%M:%S' > $DIR/since
systemd-run --quiet --unit=agent-vpn-sandbox-canary --collect /usr/bin/python3 $DIR/canary.py $PORT 1500
systemd-run --quiet --unit=agent-vpn-sandbox-tcpdump --collect -p RuntimeMaxSec=1500 /usr/bin/tcpdump -i any -n -w $DIR/exit.pcap 'not port 22 and not udp port 31494'
sleep 2
journalctl -u agent-vpn-sandbox-canary --since "\$(cat $DIR/since)" --no-pager -o cat | tail -n 1
EOF

log "== baseline: straight from the host, outside the container (the canary must see this)"
python3 - "$AVS_EXPECT_V4" "$PORT" <<'EOF'
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
s = socket.create_connection((host, port), timeout=8); s.sendall(b"direct-baseline-tcp\n"); print("  tcp: reply", s.recv(64).strip().decode()); s.close()
# canary.py records a UDP arrival without answering
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.sendto(b"direct-baseline-udp\n", (host, port)); print("  udp: datagram sent (recorded by the canary, not answered)")
EOF

log "== the storm from inside the environment, against the canary"
sb_tunnel_up
docker compose run --rm --no-deps -T -v "$AVS_ROOT/test:/kit-test:ro" \
  codex python3 /kit-test/storm.py --canary "$AVS_EXPECT_V4:$PORT" 2>&1 \
  | grep -E "canary|RESULT|VERDICT|established|LEAK" | sed 's/^/  /'
sb_teardown

log "== a real session while the exit server captures"
bash "$AVS_ROOT/test/g5-session.sh" 2>&1 | grep -E "RESULT|FAIL" | sed 's/^/  /' || true

log "== what reached the canary (the host's own address is masked)"
exit_ssh 'bash -s' <<'EOF'
mac="${SSH_CONNECTION%% *}"
journalctl -u agent-vpn-sandbox-canary --since "$(cat /tmp/agent-vpn-sandbox-canary/since)" --no-pager -o short-iso \
  | sed -E 's/^[^ ]+ [^ ]+ [^ ]+ //' | sed "s/\b$mac\b/<mac>/g" | awk '
    /canary up/ {print "  " $0; next}
    /^--- canary summary ---/ {s = 1}
    s {print "  " $0; next}
    $4 == "from" {n[$5]++}
    END {for (k in n) printf "  arrivals during the test from %s %d\n", k, n[k]}'
EOF

log "== capture on the exit server: who talked to whom"
exit_ssh "CANARY_PORT=$PORT bash -s" <<'EOF'
mac="${SSH_CONNECTION%% *}"
me="$(hostname -I)"
canary_port="$CANARY_PORT"
echo "  capture: $(wc -c < /tmp/agent-vpn-sandbox-canary/exit.pcap) bytes, $(tcpdump -r /tmp/agent-vpn-sandbox-canary/exit.pcap -n 2>/dev/null | wc -l) packets"
# Captured on "any": tcpdump prints INTERFACE and DIRECTION before IP|IP6,
# so the fields are counted from the IP token.
tcpdump -r /tmp/agent-vpn-sandbox-canary/exit.pcap -tt -n 2>/dev/null | awk -v mac="$mac" -v ME=" $me " -v canary="$canary_port" '
  function cls(ip) { if (index(ME, " " ip " ")) return "exit"; if (ip == mac) return "host"; return "other" }
  function split_host_port(str, family,   n, p) {
    n = split(str, a, ".")
    if (family == "IP" && n == 5) { p = a[5]; ip = a[1] "." a[2] "." a[3] "." a[4] }
    else if (family == "IP6" && n == 2 && a[2] ~ /^[0-9]+$/) { p = a[2]; ip = a[1] }
    else { p = "noport"; ip = str }
    port = p
  }
  {
    for (f = 1; f <= NF; f++) if ($f == "IP" || $f == "IP6") break
    if (f > NF) next
    dst = $(f + 3); sub(/:$/, "", dst)
    split_host_port($(f + 1), $f); src_ip = ip; src_port = port
    split_host_port(dst, $f); dst_ip = ip; dst_port = port
    # replies to the exit server's own connections land on ephemeral ports: one label
    label = (dst_port == 443) ? "https" : (dst_port == 53) ? "dns" : (dst_port == canary) ? "THE CANARY" \
          : (dst_port == "noport") ? "no port (ICMP, ARP, other)" : (dst_port + 0 >= 1024) ? "ephemeral (replies)" : "port " dst_port
    c[cls(src_ip) " -> " cls(dst_ip) "   " label]++
  }
  END { for (k in c) printf "  %7d  %s\n", c[k], k }' | sort -k2
EOF

log "== the exit server after the test"
exit_cleanup
exit_services | tee /tmp/agent-vpn-sandbox-services-after.txt
norm() { sed -E 's/Up N h/Up/' "$1"; }
if diff -q <(norm /tmp/agent-vpn-sandbox-services-before.txt) <(norm /tmp/agent-vpn-sandbox-services-after.txt) >/dev/null; then
  log "  services of the exit server: unchanged"
else
  log "  services of the exit server: DIFFERENT"
  diff <(norm /tmp/agent-vpn-sandbox-services-before.txt) <(norm /tmp/agent-vpn-sandbox-services-after.txt) || true
fi
exit_ssh 'echo "units: $(systemctl list-units --all --no-legend "agent-vpn-sandbox-*" | wc -l) directory: $(ls -d /tmp/agent-vpn-sandbox-canary 2>/dev/null | wc -l)"' | sed 's/^/  leftovers on the exit server — /'
rm -f /tmp/agent-vpn-sandbox-services-before.txt /tmp/agent-vpn-sandbox-services-after.txt
exit_ssh_close
