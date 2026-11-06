# session.sh — a tool running inside the sandbox.

# Common part of every command that starts something inside the sandbox: a
# healthy tunnel with a verified exit, then the session's arguments.
start_environment() { # TOOL
  # `docker compose run` turns the project bind into a host:target:mode string,
  # so a colon in the path cannot be mounted at all.
  case "$PWD" in *:*) die "the project path contains a colon, which compose run cannot mount: $PWD" ;; esac
  docker_ok
  ensure_images "$1"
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
  AVS_PROJECT="$PWD" compose run --rm --no-deps "${tty[@]}" ${git_env[@]+"${git_env[@]}"} \
    -w "/host$PWD" "$tool" "$@"
}

cmd_run() { # TOOL ARGS...
  local tool="$1"; shift
  local rc=0
  start_environment "$tool"
  session "$tool" "$@" || rc=$?
  after_session
  exit "$rc"
}

# The same tool, unattended: one prompt in, the answer out.
cmd_exec() { # TOOL PROMPT [ARGS...]
  local tool="$1" prompt="$2"; shift 2
  local rc=0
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
  start_environment "$tool"
  if [ "$#" -eq 0 ]; then session "$tool" bash -l || rc=$?; else session "$tool" bash "$@" || rc=$?; fi
  after_session
  exit "$rc"
}

# After a session: the tunnel goes with its last one, so that nothing of the
# sandbox keeps running.
after_session() {
  [ "$(live_sessions)" -eq 0 ] || return 0
  compose rm -sf tunnel >/dev/null 2>&1 || true
  TUNNEL_OURS=0
  rm -rf "$RUNDIR"
  return 0
}
