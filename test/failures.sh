#!/usr/bin/env bash
# When the tunnel fails, the sandbox must lose the network and must never fall
# back to a direct connection. Covers: the exit server unreachable, sing-box
# paused, sing-box killed with SIGKILL, the tunnel container restarted.
# Sleep/wake and reboot need a person (test/sleep-wake.sh).
#
# Needs the exit profile; no account.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

EXIT_ADDR="$AVS_EXPECT_V4"   # the address the outside world must see
HOST_IP="$AVS_EXIT_HOST"    # the server the tunnel connects to
log() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*"; }

probe() { # one request with a 5 s limit through the sandbox
  local t0 out dt
  t0=$(date +%s)
  out=$(docker exec "$1" curl -4 -s --max-time 5 https://api.ipify.org 2>/dev/null || true)
  dt=$(( $(date +%s) - t0 ))
  if [ "$out" = "$EXIT_ADDR" ]; then echo "network ok (${dt}s)"; else echo "NO NETWORK (${dt}s)"; fi
}

direct() { # the same request bound to eth0, the only possible way around
  local out
  out=$(docker exec "$1" curl -4 -s --max-time 5 --interface eth0 https://api.ipify.org 2>/dev/null || true)
  if [ -n "$out" ]; then echo "DIRECT CONNECTION SUCCEEDED"; else echo "no direct path"; fi
}

wait_ok() { # container, seconds
  local t0 i
  t0=$(date +%s)
  for i in $(seq 1 "$2"); do
    if [ "$(docker exec "$1" curl -4 -s --max-time 3 https://api.ipify.org 2>/dev/null || true)" = "$EXIT_ADDR" ]; then
      echo "recovered after $(( $(date +%s) - t0 ))s"; return 0
    fi
    sleep 1
  done
  echo "NOT recovered within $2 s"; return 1
}

cleanup() {
  docker exec "$TUNNEL" iptables-legacy -D OUTPUT -d "$HOST_IP" -j DROP >/dev/null 2>&1 || true
  docker unpause "$TUNNEL" >/dev/null 2>&1 || true
  docker rm -f f-env f-env-2 >/dev/null 2>&1 || true
}
finish() {
  cleanup
  sb_teardown   # nothing of the sandbox keeps running after a test
}
trap finish EXIT

sb_tunnel_up

start_env() { sb_compose run -d --no-deps --name "$1" codex sleep 3600 >/dev/null; }

log "baseline"
start_env f-env
log "  probe:  $(probe f-env)"
log "  probe:  $(probe f-env)"
log "  direct: $(direct f-env)"

log "--- the exit server unreachable (everything to it is dropped inside the namespace)"
docker exec "$TUNNEL" iptables-legacy -I OUTPUT 1 -d "$HOST_IP" -j DROP
for i in 1 2 3; do log "  probe:  $(probe f-env)"; done
log "  direct: $(direct f-env)"
docker exec "$TUNNEL" iptables-legacy -D OUTPUT -d "$HOST_IP" -j DROP
log "  after the exit server is back: $(wait_ok f-env 60)"

log "--- sing-box paused"
docker pause "$TUNNEL" >/dev/null
for i in 1 2; do log "  probe:  $(probe f-env)"; done
log "  direct: $(direct f-env)"
docker unpause "$TUNNEL" >/dev/null
log "  after unpause: $(wait_ok f-env 60)"

log "--- sing-box killed with SIGKILL"
docker kill --signal KILL "$TUNNEL" >/dev/null
log "  tunnel container: $(docker inspect -f '{{.State.Status}}' "$TUNNEL")"
log "  probe:  $(probe f-env)"
log "  direct: $(direct f-env)"
log "  interfaces left in the old namespace: $(docker exec f-env ip -br link 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"

log "--- the tunnel is started again"
sb_compose up -d --wait --wait-timeout 150 tunnel >/dev/null 2>&1
log "  tunnel container: $(docker inspect -f '{{.State.Status}}' "$TUNNEL")"
log "  old environment, probe: $(probe f-env)"
log "  old environment, direct: $(direct f-env)"
start_env f-env-2
log "  new environment, probe: $(probe f-env-2)"

log "--- the tunnel container is restarted under a running environment"
sb_compose restart tunnel >/dev/null 2>&1
log "  environment from before the restart, probe: $(probe f-env-2)"
log "  environment from before the restart, direct: $(direct f-env-2)"
docker rm -f f-env >/dev/null 2>&1 || true
start_env f-env
log "  environment started after the restart, probe: $(probe f-env)"

log "done; the tunnel is stopped by the exit trap"
