# shellcheck shell=bash
# session.sh — a tool running inside the sandbox.

# Common part of every command that starts something inside the sandbox: a
# healthy tunnel with a verified exit, then the session's arguments.
start_environment() { # TOOL
  # `docker compose run` turns the project bind into a host:target:mode string,
  # so a colon in the path cannot be mounted at all.
  case "$PWD" in *:*) die "the project path contains a colon, which compose run cannot mount: $PWD" ;; esac
  docker_ok
  ensure_images "$1"
  adopt_old_home "$1"
  reap_stale
  tunnel_up
  check_egress "$1"
  git_identity
  tty=(-T)
  if [ -t 0 ]; then tty=(); fi   # a terminal for the session when there is one
  return 0
}

session() { # TOOL COMPOSE-RUN ARGUMENTS... — a one-off container in the project directory
  local tool="$1"; shift
  local -a vols
  local name target
  vols=()
  while read -r name target; do vols+=(-v "$name:$target"); done < <(project_volumes)
  # shellcheck disable=SC2154
  AVS_PROJECT="$PWD" compose run --rm --no-deps ${tty[@]+"${tty[@]}"} ${git_env[@]+"${git_env[@]}"} ${vols[@]+"${vols[@]}"} \
    -w "/host$PWD" "$tool" "$@"
}

cmd_run() { # TOOL ARGS...
  local tool="$1"; shift
  local rc=0
  tool_load "$tool"
  start_environment "$tool"
  if [ ${#tty[@]} -eq 0 ]; then watch_tunnel & WATCHER=$!; fi
  # A command given to `compose run` replaces the image's CMD, where the
  # tool's name was: without it the arguments reach the entrypoint alone.
  session "$tool" "$TOOL_BIN" "$@" || rc=$?
  after_session
  exit "$rc"
}

# The same tool, unattended: one prompt in, the answer out.
cmd_exec() { # TOOL PROMPT [ARGS...]
  local tool="$1" prompt="$2"; shift 2
  local rc=0
  tool_load "$tool"
  start_environment "$tool"
  session "$tool" $TOOL_EXEC "$prompt" "$@" </dev/null || rc=$?
  after_session
  exit "$rc"
}

# An ordinary shell inside the sandbox, in the project directory: for a
# development server, a build, a look around. The entrypoint's gate applies.
cmd_shell() {
  local tool="$1"; shift
  local rc=0
  tool_load "$tool"   # its own home volume, among the rest
  start_environment "$tool"
  if [ ${#tty[@]} -eq 0 ]; then watch_tunnel & WATCHER=$!; fi
  if [ "$#" -eq 0 ]; then session "$tool" bash -l || rc=$?; else session "$tool" bash "$@" || rc=$?; fi
  after_session
  exit "$rc"
}

# While an interactive session runs, a notification when the tunnel loses its
# exit and when it gets it back: the tool's own interface is not touched.
watch_tunnel() {
  local last="" st
  while :; do
    st="$(docker inspect -f '{{.State.Health.Status}}' "$TUNNEL" 2>/dev/null)" || st=absent
    if [ "$st" != "$last" ]; then
      if [ "$st" = unhealthy ]; then
        notify "agent-vpn-sandbox: the tunnel lost its exit" "The sandbox has no network until the tunnel recovers."
      elif [ "$st" = healthy ] && [ "$last" = unhealthy ]; then
        notify "agent-vpn-sandbox: the tunnel recovered" "The exit is back."
      fi
      last="$st"
    fi
    sleep 5
  done
}

# After a session: with the last one the tunnel goes too, so that nothing of
# the sandbox keeps running — unless an idle timeout keeps it warm for a while.
after_session() {
  [ "$WATCHER" -ne 0 ] && { kill "$WATCHER" 2>/dev/null; WATCHER=0; }
  [ "$(live_sessions)" -eq 0 ] || return 0
  if [ "$IDLE_STOP" -gt 0 ] && [ "$(tunnel_state)" = healthy ]; then
    # A detached helper stops the tunnel once the timeout has passed.
    nohup sh -c "sleep $((IDLE_STOP * 60)); [ \"\$(docker ps -q --filter \"label=com.docker.compose.project=$PROJECT\" --filter \"label=com.docker.compose.oneoff=True\" | wc -l)\" -eq 0 ] && docker rm -f $TUNNEL >/dev/null 2>&1; [ -z \"\$(docker ps -q --filter name=^/$TUNNEL\$)\" ] && rm -rf '$RUNDIR'" \
      >/dev/null 2>&1 &
    # shellcheck disable=SC2034
    TUNNEL_OURS=0
    return 0
  fi
  compose rm -sf tunnel >/dev/null 2>&1 || true
  # shellcheck disable=SC2034
  TUNNEL_OURS=0
  rm -rf "$RUNDIR"
  return 0
}
