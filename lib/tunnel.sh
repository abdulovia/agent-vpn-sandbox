# shellcheck shell=bash
# tunnel.sh — the profile and the life of the tunnel.

# True when the exit profile can be read: the file in AVS_PROFILE_JSON, the
# Keychain item (a Mac), or the profile file (anywhere else).
profile_available() {
  if [ -n "$PROFILE_JSON" ]; then [ -r "$PROFILE_JSON" ]
  elif [ "$PROFILE_STORE" = keychain ]; then
    /usr/bin/security find-generic-password -s "$PROFILE_SERVICE" -a "$PROFILE_ACCOUNT" -w >/dev/null 2>&1
  else
    [ -r "$PROFILE_FILE" ]
  fi
}

profile_field() { # JQ-EXPRESSION FILE — the value, or nothing
  jq -r "$1 // empty" "$2" 2>/dev/null
}

# Reads the exit profile into the run directory and exports what compose.yaml
# and the containers expect. Nothing is printed.
load_profile() {
  local sha
  [ -n "$PROFILE_SHA" ] && return 0
  umask 077
  mkdir -p "$RUNDIR" && chmod 700 "$RUNDIR"
  if ! profile_read > "$RUNDIR/tunnel_profile.new" 2>/dev/null || [ ! -s "$RUNDIR/tunnel_profile.new" ]; then
    rm -f "$RUNDIR/tunnel_profile.new"
    die "no exit profile. Set it with 'avs profile set' (the profile as JSON on stdin), 'avs profile import' from another computer (the encrypted blob on stdin), or AVS_PROFILE_JSON."
  fi
  if ! jq -e . "$RUNDIR/tunnel_profile.new" >/dev/null 2>&1; then
    rm -f "$RUNDIR/tunnel_profile.new"; die "the exit profile is damaged: not JSON."
  fi
  EXPECT_V4="$(profile_field .exit.ipv4 "$RUNDIR/tunnel_profile.new")"
  [ -n "$EXPECT_V4" ] || { rm -f "$RUNDIR/tunnel_profile.new"; die "the exit profile is damaged: no exit.ipv4."; }
  EXPECT_V6="$(profile_field .exit.ipv6 "$RUNDIR/tunnel_profile.new")"
  # Where the tunnel connects: the outbound's server, or the endpoint's first peer.
  if [ "$(profile_field 'has("endpoint")' "$RUNDIR/tunnel_profile.new")" = true ]; then
    EXIT_HOST="$(profile_field '.endpoint.peers[0].address' "$RUNDIR/tunnel_profile.new")"
    EXIT_PORT="$(profile_field '.endpoint.peers[0].port' "$RUNDIR/tunnel_profile.new")"
  else
    EXIT_HOST="$(profile_field .outbound.server "$RUNDIR/tunnel_profile.new")"
    EXIT_PORT="$(profile_field '.outbound.server_port // 443' "$RUNDIR/tunnel_profile.new")"
  fi
  [ -n "$EXIT_HOST" ] && [ -n "$EXIT_PORT" ] || { rm -f "$RUNDIR/tunnel_profile.new"; die "the exit profile is damaged: no server to reach."; }
  sha="$(sha256 "$RUNDIR/tunnel_profile.new")"
  if [ "$sha" != "$(cat "$RUNDIR/tunnel_profile.sha" 2>/dev/null)" ] || [ ! -r "$RUNDIR/tunnel_profile" ]; then
    # The file itself may be world-readable: the private directory protects it
    # on the host, and inside the tunnel container sing-box runs as its own user.
    mv "$RUNDIR/tunnel_profile.new" "$RUNDIR/tunnel_profile"
    chmod 644 "$RUNDIR/tunnel_profile"
    printf '%s\n' "$sha" > "$RUNDIR/tunnel_profile.sha"
  else
    rm -f "$RUNDIR/tunnel_profile.new"
  fi
  export AVS_PROFILE_FILE="$RUNDIR/tunnel_profile"
  export AVS_PROFILE_SHA="$sha"
  export AVS_EXPECT_V4="$EXPECT_V4"
  export AVS_EXPECT_V6="$EXPECT_V6"
  export AVS_EXIT_HOST="$EXIT_HOST" AVS_EXIT_PORT="$EXIT_PORT"
  PROFILE_SHA="$sha"
}

tunnel_state() { # absent | stopped | starting | healthy | unhealthy
  local s
  s="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$TUNNEL" 2>/dev/null)" || { echo absent; return 0; }
  case "$s" in
    running*) echo "${s#running }" ;;
    *)        echo stopped ;;   # created, exited, dead: a container exists but nothing runs
  esac
}

tunnel_label() { docker inspect -f "{{index .Config.Labels \"$1\"}}" "$TUNNEL" 2>/dev/null; }

tunnel_age() { # seconds since the tunnel container started
  local started
  started="$(docker inspect -f '{{.State.StartedAt}}' "$TUNNEL" 2>/dev/null)"
  started="${started%%.*}"
  [ -n "$started" ] || { echo 999999; return 0; }
  # BSD date on a Mac, GNU date elsewhere.
  echo $(( $(date -u +%s) - $(date -u -j -f '%Y-%m-%dT%H:%M:%S' "$started" +%s 2>/dev/null || date -u -d "$started" +%s 2>/dev/null || echo 0) ))
}

live_sessions() { # one-off tool containers started by `compose run`
  docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.oneoff=True" \
    | wc -l | tr -d ' '
}

fw_rule_ok() { # the firewall of the tunnel namespace, as the entrypoint installs it
  docker exec "$TUNNEL" avs-iptables -C OUTPUT -o eth0 -m owner ! --uid-owner "$SINGBOX_UID" -m conntrack --ctstate NEW -j DROP >/dev/null 2>&1 \
    && docker exec "$TUNNEL" avs-iptables -6 -C OUTPUT -o eth0 -m owner ! --uid-owner "$SINGBOX_UID" -m conntrack --ctstate NEW -j DROP >/dev/null 2>&1
}

# TCP to the outbound server's port from the host's own network, the path Docker uses.
exit_port_state() { # open | closed
  local rc=0
  # BSD nc on a Mac (the limit is -G), any other nc (-w).
  nc -z -G 6 "$EXIT_HOST" "$EXIT_PORT" >/dev/null 2>&1 || nc -z -w 6 "$EXIT_HOST" "$EXIT_PORT" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then echo open; else echo closed; fi
}

# Why the tunnel does not work, in words: the last check, and whether the
# exit server is reachable at all. No secrets, no addresses.
tunnel_reason() {
  local out
  echo "  last lines of the tunnel's log:"
  compose logs --tail 4 tunnel 2>&1 | sed 's/^/    /'
  out="$(docker inspect -f '{{range .State.Health.Log}}{{.Output}}{{end}}' "$TUNNEL" 2>/dev/null | sed '/^$/d' | tail -n 1)"
  echo "  last exit check: ${out:-no entries}"
  case "$out" in
    *"is not the exit"*)
      echo "  the tunnel works, but the traffic does not leave through the exit address" ;;
    *"no echo service answered")
      if [ "$(exit_port_state)" = closed ]; then
        echo "  the exit server's port does not answer: the server is down, or this network cannot reach it"
      else
        echo "  the exit server's port answers, but nothing gets through: credentials rejected, protocol mismatch, or the echo services are down"
      fi ;;
    *"echo services saw"*)
      echo "  not every echo service answered: try again in a minute" ;;
  esac
  return 0
}

ensure_images() { # TOOL
  local tool="$1" img
  for img in "avs/tunnel:$TUNNEL_TAG" "avs/base:$BASE_TAG" "avs/$tool:$(tool_tag "$tool")"; do
    docker image inspect "$img" >/dev/null 2>&1 && continue
    # compose.yaml asks for the exit's address and the profile's file even to
    # build, and a session or a sign-in builds before its tunnel loads them.
    [ -n "$PROFILE_SHA" ] || load_profile
    say "building the images (the first run, or changed inputs; needs the network)…"
    # One after another: a tool image is FROM the base image, which has to
    # exist before compose resolves it.
    local svc rc=0
    for svc in tunnel base "$tool"; do
      compose build "$svc" 2>&1 | tail -n 3 || rc=$?
    done
    [ "$rc" -eq 0 ] || die "the images could not be built."
    break
  done
}

tunnel_up() {
  local state
  load_profile
  state="$(tunnel_state)"
  if [ "$state" = healthy ]; then
    # Never under sessions: they share the tunnel's namespace.
    if [ "$(live_sessions)" -gt 0 ]; then return 0; fi
    # The same profile, and not a login tunnel left behind: reuse it.
    if [ "$(tunnel_label avs.profile-sha)" = "$PROFILE_SHA" ] && [ "$(tunnel_label avs.socks)" != 1 ]; then return 0; fi
  elif [ "$(live_sessions)" -gt 0 ]; then
    # Not recreated under sessions: waited for, AVS_TUNNEL_WAIT seconds (the
    # e2e shortens it), and then the launch fails and leaves them alone.
    say "the tunnel has not confirmed its exit yet, and sessions are running: waiting, recreating nothing."
    local waited=0
    while [ "$waited" -lt "${AVS_TUNNEL_WAIT:-90}" ]; do
      sleep 2; waited=$((waited + 2))
      [ "$(tunnel_state)" = healthy ] && return 0
    done
    die "the tunnel did not confirm its exit within ${AVS_TUNNEL_WAIT:-90} s. Running sessions are left alone.$(echo; tunnel_reason)"
  fi
  with_lock tunnel_create
}

tunnel_create() { # [with-socks]
  # A stopped or broken container is replaced: it keeps a stale health status,
  # and its configuration may be older than compose.yaml.
  local state
  compose rm -sf tunnel >/dev/null 2>&1 || true
  # shellcheck disable=SC2034
  TUNNEL_OURS=1
  AVS_SOCKS="${1:-0}" compose up -d --wait --wait-timeout 150 tunnel >/dev/null 2>&1 || {
    state="$(tunnel_state)"
    if [ "$state" = unhealthy ]; then
      die "exit not confirmed: the tunnel came up, but the outside world does not see the exit address.$(echo; tunnel_reason)"
    fi
    die "the tunnel did not come up ($(tunnel_state)).$(echo; tunnel_reason)"
  }
}

# What a killed launcher leaves behind: a tunnel without sessions, temporary
# directories, a run directory without a tunnel. A tunnel younger than two
# minutes is left alone: another launch may be bringing its session up. With
# an idle timeout the tunnel is meant to outlive its sessions, so a healthy
# one is not touched at all. "Older" is AVS_STALE_AFTER seconds, 120 unless
# the e2e shortens it.
reap_stale() {
  local d state
  for d in "${TMPDIR%/}"/avs.* "${TMPDIR%/}"/avs-*.??????; do
    [ -d "$d" ] || continue
    [ -n "$(find "$d" -maxdepth 0 -mmin +60 2>/dev/null)" ] && rm -rf "$d"
  done
  state="$(tunnel_state)"
  if [ "$state" = absent ]; then
    [ -z "$PROFILE_SHA" ] && rm -rf "$RUNDIR"
    return 0
  fi
  if [ "$(live_sessions)" -eq 0 ]; then
    if [ "$state" = stopped ] || { [ "${IDLE_STOP:-0}" = 0 ] && [ "$(tunnel_age)" -gt "${AVS_STALE_AFTER:-120}" ]; }; then
      compose rm -sf tunnel >/dev/null 2>&1 || true
      [ -z "$PROFILE_SHA" ] && rm -rf "$RUNDIR"
    fi
  fi
  return 0
}

# The outer gate: Docker's own healthcheck of the tunnel, which asks echo
# services from inside the namespace. If it ran within the last half minute it
# counts; otherwise a throw-away container repeats it. The tool container
# then checks the exit again in its entrypoint.
egress_ok() { # TOOL
  compose run --rm --no-deps -T --entrypoint "$GATE" "$1" >/dev/null 2>&1
}

check_egress() { # TOOL
  local last age
  last="$(docker inspect -f '{{range .State.Health.Log}}{{.End.Unix}}{{end}}' "$TUNNEL" 2>/dev/null | tail -n 1)"
  age=$(( $(date +%s) - ${last:-0} ))
  if [ "$age" -lt 35 ]; then return 0; fi
  egress_ok "$1" || die "exit not confirmed — the tool is not started. $(compose run --rm --no-deps -T --entrypoint "$GATE" "$1" 2>&1 | tail -n 1)"
}
