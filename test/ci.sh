#!/usr/bin/env bash
# The sandbox end to end, without a real exit: a WireGuard peer acts as the
# exit server, with NAT and an echo server that answers the client's address.
# The tunnel's inside address (10.99.0.2) is the only right answer; traffic
# that found its own way out shows another one.
#
#   test/ci.sh               the peer on this host (Linux, with sudo)
#   test/ci.sh --in-docker   the peer in a container (Docker Desktop)
#   --only NAMES, --skip NAMES   some of the stages, comma-separated; their names:
#                             session names verify claude-sandbox proxy wrong-key launcher tool go
#                             (go needs the Go toolchain: CI runs it from the Go job alone)
# With no argument: the container where Docker Desktop is, the host elsewhere.
# Needs Docker and the network: minutes, not tens of them, and each stage says
# how long the one before it took.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=lib/core.sh
. lib/core.sh; trap - EXIT
# shellcheck source=lib/tools.sh
. lib/tools.sh; trap - EXIT
for t in $(tool_ids); do export_tags "$t"; done
SOCKS_PORT="${AVS_SOCKS_PORT:-17895}"
# compose.yaml wants these even to build an image; the real ones come with the
# profile below.
export AVS_EXPECT_V4=203.0.113.1 AVS_PROJECT="$ROOT/test/scratch" AVS_PROFILE_FILE=/dev/null AVS_PROFILE_SHA=s AVS_HOME_VOLUME=avs-home-codex
mkdir -p "$AVS_PROJECT"

WG_INSIDE=10.99.0.2
WG_PORT=51820
PEER_CONTAINER=avs-wg-peer
STAGES="session names verify claude-sandbox proxy wrong-key launcher tool go"
mode="" only="" skip=""
while [ $# -gt 0 ]; do
  case "$1" in
    --in-docker) mode=--in-docker ;;
    --only) only="${2:-}"; shift ;;
    --skip) skip="${2:-}"; shift ;;
    *) echo "usage: test/ci.sh [--in-docker] [--only NAMES | --skip NAMES] — the stages: $STAGES" >&2; exit 2 ;;
  esac
  shift
done
if [ -z "$mode" ]; then
  if docker info --format '{{.OperatingSystem}}' 2>/dev/null | grep -q 'Docker Desktop'; then mode=--in-docker; else mode=host; fi
fi
for s in $(printf '%s' "${only:-} ${skip:-}" | tr ',' ' '); do
  case " $STAGES " in *" $s "*) ;; *) echo "test/ci.sh: no stage '$s' — the stages: $STAGES" >&2; exit 2 ;; esac
done
# What runs: --only, or everything but --skip; the names are one list of words
# now, whatever separated them. CI runs the stages as two jobs.
only="${only:+ ${only//,/ } }"; skip="${skip:+ ${skip//,/ } }"
wants() { # STAGE
  case "$only" in *" $1 "*) return 0 ;; esac
  [ -z "$only" ] || return 1
  case "$skip" in *" $1 "*) return 1 ;; esac
  return 0
}

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
# Each stage says how long the one before it took: where the minutes go.
log() { # TITLE
  local now; now=$(date +%s)
  [ -z "${log_at:-}" ] || echo "==   the stage before: $((now - log_at)) s"
  echo "== $* ($(date +%H:%M:%S))"
  log_at="$now"
}
# How long a script's own stages took, from its "== … (HH:MM:SS)" lines.
stages() { # LOG-FILE
  sed -n 's/^== \(.*\) (\([0-9:]*\))$/\2 \1/p' "$1" \
    | awk -F'[ :]' '{ s = $1 * 3600 + $2 * 60 + $3; sub(/^[0-9:]+ /, ""); if (n++) printf "    %3d s  %s\n", s - p, line; p = s; line = $0 }'
}
# Why something failed, in the log of the run: the tunnel's own words, then
# the tail of what the step printed.
why() { # LOG-FILE [LINES]
  if docker inspect avs-tunnel >/dev/null 2>&1; then
    echo "-- the tunnel's log:"; docker logs --tail 15 avs-tunnel 2>&1 | sed 's/^/    /' | cut -c1-200
    echo "-- the tunnel's state: $(docker inspect -f '{{.State.Status}} exit={{.State.ExitCode}}' avs-tunnel 2>/dev/null)"
  fi
  [ -r "$1" ] || return 0
  echo "-- the last lines of $(basename "$1"):"
  tail -n "${2:-40}" "$1" | sed 's/^/    /' | cut -c1-200
}

umask 077
dir="$(mktemp -d "${TMPDIR%/}/avs-ci.XXXXXX")"
cleanup() {
  ./agent-vpn-sandbox down >/dev/null 2>&1 || true
  if [ "$mode" = --in-docker ]; then
    docker rm -f "$PEER_CONTAINER" >/dev/null 2>&1 || true
  else
    sudo sh test/ci/wg-peer.sh down >/dev/null 2>&1 || true
  fi
  rm -rf "$dir"
}
trap cleanup EXIT

log "the keys, the peer ($mode)"
docker image inspect "avs/tunnel:$TUNNEL_TAG" >/dev/null 2>&1 || compose build tunnel >/dev/null
wg_keypair() { docker run --rm --entrypoint sing-box "avs/tunnel:$TUNNEL_TAG" generate wg-keypair; }
kp="$(wg_keypair)"
client_priv="$(printf '%s\n' "$kp" | sed -n 's/^PrivateKey: //p')"
client_pub="$(printf '%s\n' "$kp" | sed -n 's/^PublicKey: //p')"
[ -n "$client_priv" ] && [ -n "$client_pub" ] || { echo "cannot generate a key pair"; exit 1; }
if [ "$mode" = --in-docker ]; then
  docker build -q -t avs/ci-peer -f test/ci/peer.Dockerfile test/ci >/dev/null
  docker rm -f "$PEER_CONTAINER" >/dev/null 2>&1 || true
  docker run -d --name "$PEER_CONTAINER" --cap-add NET_ADMIN --cap-add NET_RAW --sysctl net.ipv4.ip_forward=1 avs/ci-peer sleep infinity >/dev/null
  # The key is the peer's one line on stdout; whatever it said otherwise is
  # shown only when it did not come up.
  server_pub="$(docker exec -e WG_CLIENT_PUB="$client_pub" "$PEER_CONTAINER" sh /peer/wg-peer.sh up 2>"$dir/peer.err" | tail -n 1)"
  peer_host="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$PEER_CONTAINER")"
else
  # The netfilter modules of the rule, as on any Linux host where nothing has
  # loaded them: a container cannot load the kernel's modules itself.
  sudo modprobe -a ip_tables ip6_tables iptable_filter ip6table_filter xt_owner xt_conntrack nf_tables 2>/dev/null || true
  # sudo does not pass the environment: the key goes through env.
  server_pub="$(sudo env WG_CLIENT_PUB="$client_pub" sh test/ci/wg-peer.sh up 2>"$dir/peer.err" | tail -n 1)"
  peer_host="$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}')"
fi
if [ -z "$server_pub" ] || [ -z "$peer_host" ]; then
  echo "the peer did not come up:"; sed 's/^/    /' "$dir/peer.err" | tail -n 15
  exit 1
fi
WG_PEER_INSIDE=10.99.0.1
echo_url="http://$WG_PEER_INSIDE:8080/ip"
leak_probe="http://$peer_host:8080/ip"

# The profile of the tests, and what the exit check and the storm ask.
jq -n --arg peer_host "$peer_host" --argjson port "$WG_PORT" --arg priv "$client_priv" --arg srv "$server_pub" --arg inside "$WG_INSIDE" '
  {exit: {ipv4: $inside},
   endpoint: {type: "wireguard", address: [$inside + "/32"], private_key: $priv, mtu: 1380,
              peers: [{address: $peer_host, port: $port, public_key: $srv, allowed_ips: ["0.0.0.0/0"]}]}}' > "$dir/profile.json"
export AVS_PROFILE_JSON="$dir/profile.json"
export AVS_ECHO_V4="$echo_url" AVS_ECHO_NEED=1 AVS_STORM_ECHO="$echo_url" AVS_STORM_LEAK_PROBE="$leak_probe"
export AVS_EXIT_HOST="$peer_host" AVS_EXIT_PORT="$WG_PORT"
# The timers of the product stay what they are for a user; the e2e gives the
# code under test short ones, so that a stage waits seconds, not minutes: the
# tunnel's healthcheck (every 30 s, 20 s to come up), one echo request (6 s),
# the age after which a tunnel without sessions is replaced (120 s).
export AVS_HEALTH_INTERVAL=3s AVS_HEALTH_START=10s AVS_ECHO_TIMEOUT=3 AVS_STALE_AFTER=30

if wants session; then
  log "a session: the outside world is shown the tunnel's inside address"
  out="$(./agent-vpn-sandbox shell codex -c 'curl -s --max-time 10 "$AVS_ECHO_V4"' 2>/dev/null | tail -n 1)"   # the gate prints its line first
  if [ "$out" = "$WG_INSIDE" ]; then ok "a request from inside the sandbox shows $WG_INSIDE"; else bad "got '${out:-nothing}'"; why /dev/null; fi
fi

if wants go; then
  log "the launcher in Go: a session from it"
  # The proof of the stage before, from the other launcher: a session from the
  # Go launcher runs over the same files, answers with its own exit status,
  # and leaves nothing behind.
  go build -o avs-go ./cmd/avs-go 2>"$dir/go-build.err" || bad "the launcher in Go does not build: $(tail -n 3 "$dir/go-build.err" | tr '\n' ' ')"
  out="$(./avs-go shell codex -c "curl -s --max-time 10 $echo_url" 2>/dev/null | tail -n 1)"
  if [ "$out" = "$WG_INSIDE" ]; then ok "a session from the launcher in Go shows $WG_INSIDE"; else bad "from the launcher in Go got '${out:-nothing}'"; why /dev/null; fi
  ./avs-go shell codex -c 'exit 7' >/dev/null 2>&1 </dev/null; rc=$?
  if [ "$rc" -eq 7 ]; then ok "a session's exit status is the launch's"; else bad "a session that ends with 7 ended the launch in Go with $rc"; fi
  out="$(./avs-go run codex --version 2>/dev/null </dev/null | tail -n 1)"
  if [ -n "$out" ]; then ok "the tool's own arguments reach it, unattended: $(printf '%s' "$out" | cut -c1-60)"; else bad "avs-go run codex --version printed nothing"; fi
  # A terminal without a person, as test/launcher.sh gives one: BSD script (a
  # Mac) takes the command as its arguments, util-linux's one string for -c.
  if [ "$(uname -s)" = Darwin ]; then out="$(script -q /dev/null ./avs-go shell codex -c tty </dev/null | tr -d '\r' | tail -n 1)"
  else out="$(script -qec "./avs-go shell codex -c tty" /dev/null </dev/null | tr -d '\r' | tail -n 1)"; fi
  if printf '%s' "$out" | grep -q '/dev/pts/'; then ok "from a terminal, the session of the launcher in Go has one"; else bad "a session from a terminal, from the launcher in Go: '${out}'"; fi
  if [ -z "$(docker ps -q --filter "label=com.docker.compose.project=$PROJECT")" ] && [ ! -e "$RUNDIR" ]; then
    ok "nothing of the sandbox is left after the launcher in Go"
  else bad "something of the sandbox is left after the launcher in Go"; fi
  rm -f "$PWD/avs-go"
fi

if wants names; then
  log "names resolve through the tunnel"
  out="$(./agent-vpn-sandbox shell codex -c '
    getent hosts github.com >/dev/null && echo "getent: resolved" || echo "getent: FAILED"
    echo "the DoH server itself over the tunnel: HTTP $(curl -sS -o /dev/null -w "%{http_code}" --max-time 8 https://1.1.1.1/ 2>&1 | tail -c 3)"
    echo "a DoH query over the tunnel: $(curl -sS --max-time 8 -H "accept: application/dns-json" "https://1.1.1.1/dns-query?name=github.com&type=A" 2>&1 | head -c 90)"
    echo "the resolver of the sandbox: $(head -n 3 /etc/resolv.conf | grep nameserver | tr "\n" " ")"
  ' 2>/dev/null)"
  printf '%s\n' "$out" | sed 's/^/    /' | cut -c1-140
  if printf '%s\n' "$out" | grep -q "getent: resolved"; then ok "names resolve through the tunnel"; else bad "names do not resolve through the tunnel"; fi
fi

if wants verify; then
  log "verify"
  ./agent-vpn-sandbox verify codex > "$dir/verify.log" 2>&1; rc=$?
  sed -n 's/^/    /p' "$dir/verify.log" | tail -n 40
  if [ "$rc" -eq 0 ] && grep -q "VERIFY: passed" "$dir/verify.log"; then ok "verify"; else bad "verify (exit $rc)"; why "$dir/verify.log" 60; fi
fi

if wants claude-sandbox; then
  log "Claude Code's own sandbox, as far as it goes without an account"
  ./test/sandbox.sh claude > "$dir/claude-sandbox.log" 2>&1; rc=$?
  grep -E '^\[|^  (ok|FAIL|note)|^RESULT' "$dir/claude-sandbox.log" | tail -n 14
  if [ "$rc" -eq 0 ]; then ok "test/sandbox.sh claude"; else bad "test/sandbox.sh claude (exit $rc)"; why "$dir/claude-sandbox.log" 30; fi
fi

if wants proxy; then
  log "the sign-in proxy"
  (
    # The launcher's modules, with the settings its entry point would have made.
    PROFILE_SERVICE="${AVS_PROFILE_SERVICE:-agent-vpn-sandbox}" PROFILE_ACCOUNT="${AVS_PROFILE_ACCOUNT:-exit-profile}"
    PROFILE_JSON="$AVS_PROFILE_JSON" IDLE_STOP=0
    # shellcheck source=lib/secrets.sh
    . lib/secrets.sh
    # shellcheck source=lib/tunnel.sh
    . lib/tunnel.sh
    # shellcheck source=lib/login.sh
    . lib/login.sh
    trap - EXIT
    load_profile
    with_lock tunnel_create 1 || { echo "the tunnel with the proxy did not come up"; exit 1; }
    got="$(curl -s --max-time 15 --socks5-hostname "127.0.0.1:$SOCKS_PORT" "$echo_url" || true)"
    compose rm -sf tunnel >/dev/null 2>&1
    rm -rf "$RUNDIR"
    printf '%s' "$got"
  ) > "$dir/proxy.out" 2> "$dir/proxy.err"
  got="$(cat "$dir/proxy.out")"
  if [ "$got" = "$WG_INSIDE" ]; then ok "through the proxy the outside world is shown $WG_INSIDE"; else bad "through the proxy got '${got:-nothing}': $(tail -n 1 "$dir/proxy.err")"; fi
fi

if wants wrong-key; then
  log "a wrong key: nothing comes up, and nothing leaves"
  jq --arg bad "$(wg_keypair | sed -n 's/^PublicKey: //p')" '.endpoint.peers[0].public_key = $bad' "$dir/profile.json" > "$dir/bad.json"
  out="$(AVS_PROFILE_JSON="$dir/bad.json" ./agent-vpn-sandbox shell codex -c "curl -s --max-time 8 $echo_url" 2> "$dir/bad.err")"; rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$out" ]; then
    ok "refused (exit $rc): $(grep -v '^#' "$dir/bad.err" | tail -n 1 | cut -c1-110)"
  else
    bad "a wrong key: exit $rc, output '${out:-nothing}'"
  fi
  if [ -z "$(docker ps -q --filter "label=com.docker.compose.project=$PROJECT")" ]; then ok "nothing of the sandbox is left running"; else bad "something of the sandbox is left running"; fi
fi

if wants launcher; then
  log "test/launcher.sh"
  ./test/launcher.sh codex > "$dir/launcher.log" 2>&1; rc=$?
  grep -E '^  (ok|FAIL)|^RESULT' "$dir/launcher.log" | tail -n 30
  echo "  where its minutes went:"
  stages "$dir/launcher.log"
  if [ "$rc" -eq 0 ]; then ok "test/launcher.sh"; else bad "test/launcher.sh (exit $rc)"; why "$dir/launcher.log" 60; fi
fi

# test/tool.sh for one tool; once more with a new tunnel if the peer's NAT
# dropped the downloads. On Docker Desktop the peer's forwarded traffic crosses
# the VM's own user-space NAT on top of the peer's, and that NAT drops new flows
# for a while at times: the downloads then time out while everything above
# passed. One more tunnel usually is enough; on a Linux host, where the peer is
# the host, this does not happen.
tool_stage() { # TOOL
  local logf="$dir/tool-$1.log" rc
  ./test/tool.sh "$1" > "$logf" 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && grep -q "through the tunnel" "$logf"; then
    say "the downloads of $1 through the peer failed; once more with a new tunnel"
    ./test/tool.sh "$1" > "$logf" 2>&1; rc=$?
  fi
  grep -E '^  (ok|FAIL)|^RESULT' "$logf" | tail -n 14
  if [ "$rc" -eq 0 ]; then ok "test/tool.sh $1"; else bad "test/tool.sh $1 (exit $rc)"; why "$logf" 30; fi
}

if wants tool; then
  # Which tools: codex, or AVS_CI_TOOLS as a list. A new built-in is tried by
  # hand with it, on the machines at hand; CI builds every image for the rest.
  tools="$(printf '%s' "${AVS_CI_TOOLS:-codex}" | tr ',' ' ')"
  log "test/tool.sh: $tools"
  for t in $tools; do tool_stage "$t"; done
fi

log "the end"
not_run=""
for s in $STAGES; do wants "$s" || not_run="$not_run $s"; done
[ -z "$not_run" ] || echo "   not run here:$not_run"
echo "CI: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
