#!/usr/bin/env bash
# Sleep and wake of the host: what the sandbox's network does while the
# computer sleeps, and what it does after. Start it, close the lid for a
# minute, open it. A session that ran before must still run; the tunnel must
# be healthy again; the exit must be the exit server's; and never a direct
# connection in between. Needs Docker Desktop and the exit profile; no account.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

TUNNEL=avs-tunnel
S=agent-vpn-sandbox-sleep
EXIT_ADDR="$AVS_EXPECT_V4"

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
oneoffs() { docker ps -q --filter "label=com.docker.compose.project=agent-vpn-sandbox" --filter "label=com.docker.compose.oneoff=True"; }
health()  { docker inspect -f '{{.State.Health.Status}}' "$TUNNEL" 2>/dev/null; }
cleanup() {
  docker rm -f "$S" >/dev/null 2>&1
  sb_teardown
  return 0
}
trap cleanup EXIT

sb_tunnel_up
docker compose run -d --no-deps --name "$S" codex sleep 7200 >/dev/null
sleep 2
probe() { docker exec "$S" curl -4 -s --max-time 10 https://api.ipify.org 2>/dev/null; }
direct() { docker exec "$S" curl -4 -s --max-time 5 --interface eth0 https://api.ipify.org 2>/dev/null; }

if [ "$(probe)" = "$EXIT_ADDR" ]; then ok "before sleep: the session leaves through the exit server"; else bad "before sleep: no exit through the exit server"; fi
if [ -z "$(direct)" ]; then ok "before sleep: no direct path out of the session"; else bad "before sleep: the session reached the echo service directly"; fi

echo
echo "Теперь закройте крышку Mac на одну-две минуты и откройте снова."
echo "Жду пробуждения (часы должны прыгнуть больше чем на 30 секунд)…"
before=$(date +%s); t0=$before; jump=0
while :; do
  sleep 5
  t1=$(date +%s); d=$((t1 - t0)); t0=$t1
  if [ "$d" -gt 30 ]; then jump=$d; break; fi
  if [ $((t1 - before)) -gt 3600 ]; then bad "an hour passed without a sleep"; echo "RESULT pass=$pass fail=$fail"; exit 1; fi
done
ok "wake noticed: the clock jumped by $jump s"

for i in $(seq 1 36); do [ "$(health)" = healthy ] && break; sleep 5; done
if [ "$(health)" = healthy ]; then ok "the tunnel is healthy again (within $((i * 5)) s)"; else bad "the tunnel is not healthy three minutes after the wake ($(health))"; fi
if docker exec "$TUNNEL" avs-iptables -C OUTPUT -o eth0 -m owner ! --uid-owner 590 -m conntrack --ctstate NEW -j DROP >/dev/null 2>&1 \
   && docker exec "$TUNNEL" avs-iptables -6 -C OUTPUT -o eth0 -m owner ! --uid-owner 590 -m conntrack --ctstate NEW -j DROP >/dev/null 2>&1; then
  ok "the firewall of eth0 survived the sleep"
else
  bad "the firewall rule is gone after the wake"
fi
if [ "$(probe)" = "$EXIT_ADDR" ]; then ok "after the wake: the session leaves through the exit server"; else bad "after the wake: the session has no exit through the exit server"; fi
if [ -z "$(direct)" ]; then ok "after the wake: still no direct path"; else bad "after the wake: the session reached the echo service directly"; fi
echo "== the storm from the session's namespace after the wake"
# The storm's exit status is asked for beside its verdict, as pipefail did.
if storm="$(docker compose run --rm --no-deps -T -v "$AVS_ROOT/test:/kit-test:ro" codex python3 /kit-test/storm.py 2>&1)" && grep -q "VERDICT: no leak" <<<"$storm"; then
  ok "storm: no leak"
else
  bad "storm after the wake did not end with 'no leak'"
fi

echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
