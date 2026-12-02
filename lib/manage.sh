# shellcheck shell=bash
# manage.sh — status, doctor, logs, setup, upgrade, down, uninstall.

last_exit_check() {
  # The last line with something in it: what the template prints ends with an
  # empty one (#54).
  docker inspect -f '{{range .State.Health.Log}}{{.Start}} {{.Output}}{{end}}' "$TUNNEL" 2>/dev/null | sed '/^$/d' | tail -n 1
}

signed_in() { # TOOL — yes | no | unknown
  tool_load "$1"
  [ -n "${TOOL_SIGNED_IN:-}" ] || { echo unknown; return 0; }
  docker image inspect "$(tool_image "$1")" >/dev/null 2>&1 || { echo unknown; return 0; }
  adopt_old_home "$1"
  docker volume inspect "$HOME_VOLUME" >/dev/null 2>&1 || { echo unknown; return 0; }
  if [ "$(docker run --rm --network none -v "$HOME_VOLUME:/home/dev" --user "$(id -u):$(id -g)" --entrypoint sh \
      "$(tool_image "$1")" -c "$TOOL_SIGNED_IN && echo yes" 2>/dev/null)" = yes ]; then
    echo yes
  else
    echo no
  fi
}

cmd_status() { # [TOOL]
  local tool="${1:-}" state sign
  [ -n "$tool" ] || tool="$(default_tool)"
  tool_load "$tool"
  docker_ok
  echo "Docker:       running ($(docker info --format 'Engine {{.ServerVersion}}, {{.OperatingSystem}}' 2>/dev/null))"
  if docker image inspect "avs/tunnel:$TUNNEL_TAG" "avs/base:$BASE_TAG" "$(tool_image "$tool")" >/dev/null 2>&1; then
    echo "Images:       built (tunnel $TUNNEL_TAG, $tool $(tool_tag "$tool"))"
  else
    echo "Images:       not built — run 'avs setup'"
  fi
  if profile_available; then load_profile; fi
  if [ -n "$PROFILE_SHA" ]; then
    echo "Profile:      present; expected exit: $EXPECT_V4${EXPECT_V6:+, $EXPECT_V6}"
  else
    echo "Profile:      MISSING — 'avs profile set' (the profile as JSON on stdin) or 'avs profile import'"
  fi
  echo "Tool:         $tool ($TOOL_NAME)"
  state="$(tunnel_state)"
  case "$state" in
    healthy)
      echo "Tunnel:       running (healthy, started $(( $(tunnel_age) / 60 )) min ago)"
      echo "  last exit check: $(last_exit_check)"
      if fw_rule_ok; then echo "  firewall on eth0: installed"; else echo "  firewall on eth0: MISSING — do not use the sandbox; run 'avs down'"; fi
      echo "  sing-box: $(docker exec "$TUNNEL" sh -c 'grep -E "^(Uid|CapEff)" /proc/1/status' 2>/dev/null | tr -s '\t ' ' ' | tr '\n' ' ')"
      echo "  tun0: $(docker exec "$TUNNEL" cat /proc/net/dev 2>/dev/null | awk -F'[: ]+' '/tun0/ {printf "received %.1f MB, sent %.1f MB", $3/1048576, $11/1048576}')"
      ;;
    absent)  echo "Tunnel:       stopped (it comes up with the next session)" ;;
    stopped) echo "Tunnel:       stopped; its container is replaced by the next session" ;;
    *)       echo "Tunnel:       $state"; echo "  last exit check: $(last_exit_check)" ;;
  esac
  echo "Sessions:     $(live_sessions)$([ "${IDLE_STOP:-0}" -gt 0 ] && echo "   (the tunnel lives $IDLE_STOP min more after the last one)")"
  sign="$(signed_in "$tool")"
  case "$sign" in
    yes)    echo "Account:      signed in to $TOOL_NAME (its state is in the volume $HOME_VOLUME)" ;;
    no)     echo "Account:      not signed in to $TOOL_NAME — 'avs login $tool'" ;;
    unknown) echo "Account:      unknown — the sandbox has not been created yet, or the tool does not say" ;;
  esac
  old_home_note | sed 's/^/Note:         /'
  if host_leaves_through_exit; then
    echo "Host:         leaves through the exit address itself (a VPN to the same server is on): verify proves nothing with it"
  fi
  return 0
}

cmd_doctor() { # [TOOL]
  local ok=1 state n tool="${1:-}"
  [ -n "$tool" ] || tool="$(default_tool)"
  tool_load "$tool"
  if docker info >/dev/null 2>&1; then
    echo "ok     Docker is running ($(docker info --format 'Engine {{.ServerVersion}}' 2>/dev/null))"
  else
    echo "FAIL   Docker is not running"; ok=0
  fi
  if profile_available; then
    load_profile
  else
    echo "FAIL   no exit profile: 'avs profile set' (the profile as JSON on stdin)"; ok=0
  fi
  if [ -n "$PROFILE_SHA" ]; then echo "ok     the exit profile is readable; expected exit $EXPECT_V4${EXPECT_V6:+, $EXPECT_V6}"; fi
  if docker image inspect "avs/tunnel:$TUNNEL_TAG" "avs/base:$BASE_TAG" "$(tool_image "$tool")" >/dev/null 2>&1; then
    echo "ok     the images are built"
  else
    echo "FAIL   the images are not built for the current inputs — 'avs setup'"; ok=0
  fi
  # One pattern per -e: `\|` in a basic regular expression is a GNU extension, and
  # the BSD grep of macOS keeps the lines it was meant to drop (#50).
  n="$(docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep "^$PROJECT/" | grep -vc -e ":$TUNNEL_TAG\$" -e ":$BASE_TAG\$" -e ":$(tool_tag "$tool")\$" || true)"
  [ "${n:-0}" -eq 0 ] || echo "note   images from earlier inputs: $n ('avs upgrade' removes them)"
  state="$(tunnel_state)"
  case "$state" in
    healthy)
      echo "ok     the tunnel is running; last exit check: $(last_exit_check)"
      if fw_rule_ok; then echo "ok     the firewall on eth0 is installed"; else echo "FAIL   the firewall on eth0 is missing — 'avs down'"; ok=0; fi ;;
    absent)  echo "ok     the tunnel is stopped (it comes up with the next session)" ;;
    *)       echo "note   the tunnel is $state; without sessions it is replaced by the next session" ;;
  esac
  if [ "$state" != absent ] && [ "$(exit_port_state 2>/dev/null)" = closed ] && [ -n "$PROFILE_SHA" ]; then
    echo "note   the exit server's port does not answer right now — the tunnel will not connect"
  fi
  case "$(signed_in "$tool")" in
    yes)    echo "ok     signed in to $TOOL_NAME" ;;
    no)     echo "note   not signed in to $TOOL_NAME — 'avs login $tool'" ;;
    unknown) ;;
  esac
  if host_leaves_through_exit; then
    echo "note   the host itself leaves through the exit address (a VPN is on): 'verify' proves nothing with it"
  fi
  n="$(find "${TMPDIR%/}" -maxdepth 1 -name 'avs.*' -type d -mmin +60 2>/dev/null | wc -l | tr -d ' ')"
  [ "${n:-0}" -eq 0 ] || echo "note   stale temporary directories: $n (removed by the next session)"
  old_home_note | sed 's/^/note   /'
  [ "$ok" -eq 1 ]
}

cmd_logs() {
  docker_ok
  local tool="${1:-}"
  if [ "${1:-}" = "--debug" ]; then
    tool="${2:-}"; [ -n "$tool" ] || tool="$(default_tool)"
    tool_load "$tool"   # its own home volume
    [ "$(live_sessions)" -eq 0 ] || die "logs --debug recreates the tunnel — end the sessions first."
    load_profile
    with_lock debug_tunnel
    compose run --rm --no-deps -T --entrypoint "$GATE" "$tool" >/dev/null 2>&1 || true
    sleep 2
    compose logs --no-color --no-log-prefix --tail 80 tunnel 2>&1
    after_session
    return 0
  fi
  compose logs --no-color --no-log-prefix --tail "${1:-40}" tunnel 2>&1
  return 0
}

debug_tunnel() {
  compose rm -sf tunnel >/dev/null 2>&1 || true
  # shellcheck disable=SC2034
  TUNNEL_OURS=1
  AVS_LOG_LEVEL=debug compose up -d --wait --wait-timeout 60 tunnel >/dev/null 2>&1 || true
}

cmd_setup() { # [TOOL]
  local tool="${1:-}"
  [ -n "$tool" ] || tool="$(default_tool)"
  docker_ok
  load_profile
  ensure_images "$tool"
  say "the images are ready."
  cmd_verify "$tool"
}

cmd_upgrade() {
  docker_ok
  local t img svc rc=0
  # compose.yaml asks for the exit's address and the profile's file even to build.
  load_profile
  say "rebuilding every image without the cache (needs the network)…"
  for svc in tunnel base $(tool_ids | tr '\n' ' '); do
    compose build --pull --no-cache "$svc" 2>&1 | tail -n 3 || rc=$?
  done
  [ "$rc" -eq 0 ] || die "the images could not be rebuilt."
  docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$PROJECT/" | grep -v -e ":$TUNNEL_TAG\$" -e ":$BASE_TAG\$" \
    | while read -r img; do
        for t in $(tool_ids); do [ "$img" = "$(tool_image "$t")" ] && continue 2; done
        docker rmi "$img" >/dev/null 2>&1 || true
      done
  cmd_verify
}

# The containers of the project, by their label — what a stop goes by.
project_containers() { docker ps -aq --filter "label=com.docker.compose.project=$PROJECT"; }
remove_project_containers() {
  local ids
  ids="$(project_containers)"
  # A list of ids: meant to be split.
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
}

cmd_down() {
  docker_ok
  compose_stand_ins
  compose down --remove-orphans >/dev/null 2>&1 || true
  # Whatever compose could parse, the containers go; and it is by looking at
  # them that the sandbox is called down, not by the command having returned.
  remove_project_containers
  [ -z "$(project_containers)" ] || die "the sandbox is not down: a container of the project is still there — 'docker ps -a --filter label=com.docker.compose.project=$PROJECT'"
  rm -rf "$RUNDIR"
  echo "The sandbox is down: containers removed; images and the home volume kept."
}

cmd_uninstall() {
  docker_ok
  local v t
  compose_stand_ins
  compose down --volumes --remove-orphans >/dev/null 2>&1 || true
  remove_project_containers
  docker rmi "avs/tunnel:$TUNNEL_TAG" "avs/base:$BASE_TAG" >/dev/null 2>&1 || true
  for t in $(tool_ids); do docker rmi "$(tool_image "$t")" >/dev/null 2>&1 || true; done
  for v in $(docker volume ls -q | grep "^$PROJECT-"); do docker volume rm "$v" >/dev/null 2>&1 || true; done
  rm -rf "$RUNDIR"
  echo "Removed: containers, volumes (the home volume with the accounts included) and images. The exit profile in $(profile_where) and the directory $ROOT are not touched."
}

# ---- a tool's configuration -------------------------------------------------

cmd_config() { # TOOL show | edit | path
  local tool="$1" f rc=0 img
  tool_load "$tool"
  docker_ok
  [ -n "${TOOL_CONFIG:-}" ] || die "$TOOL_NAME does not say where it keeps its configuration."
  docker volume inspect "$HOME_VOLUME" >/dev/null 2>&1 || die "the sandbox has not been created on this computer — run 'avs setup'."
  img="$(tool_image "$tool")"
  case "${2:-}" in
    path)
      echo "$TOOL_CONFIG, in the volume $HOME_VOLUME" ;;
    show)
      docker run --rm --network none -v "$HOME_VOLUME:/home/dev" --user "$(id -u):$(id -g)" --entrypoint cat "$img" "$TOOL_CONFIG" 2>/dev/null \
        || echo "(the file does not exist yet: it appears on the first run)" ;;
    edit)
      umask 077
      private_dir >/dev/null
      f="$TMPDIR_KIT/config"
      docker run --rm --network none -v "$HOME_VOLUME:/home/dev" --user "$(id -u):$(id -g)" --entrypoint cat "$img" "$TOOL_CONFIG" > "$f" 2>/dev/null || true
      "${EDITOR:-vi}" "$f" || rc=$?
      if [ "$rc" -ne 0 ]; then rm -f "$f"; die "the editor exited with $rc; the configuration is not changed."; fi
      docker run --rm -i --network none -v "$HOME_VOLUME:/home/dev" --user "$(id -u):$(id -g)" --entrypoint sh "$img" \
        -c "mkdir -p \"\$(dirname \"$TOOL_CONFIG\")\" && cat > \"$TOOL_CONFIG\"" < "$f"
      rm -f "$f"
      echo "Saved; it applies from the next session." ;;
    *) usage 1 ;;
  esac
}
