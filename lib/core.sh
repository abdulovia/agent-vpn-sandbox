# shellcheck shell=bash
# core.sh — state and helpers every command relies on. Sourced by the launcher,
# directly by the tests. The state below is read in the other modules.
# shellcheck disable=SC2034

# A Mac always sets it; a Linux runner does not.
TMPDIR="${TMPDIR:-/tmp}"

PROJECT=avs
TUNNEL=$PROJECT-tunnel
SINGBOX_UID=590
# The home volume of the tool a command is about: its own, so that one tool's
# token is not another's. Until a tool is loaded it names the shared home of an
# earlier version, which compose commands that mount nothing may use.
HOME_VOLUME=$PROJECT-home
export AVS_HOME_VOLUME="$HOME_VOLUME"
home_volume() { echo "$PROJECT-home-$1"; }
GATE=/usr/local/lib/avs/egress-check.sh

# Per-invocation temporary directory (secrets in transit); removed on exit.
TMPDIR_KIT=""
# The profile of the running tunnel. One stable path for the life of the
# tunnel: a new path on every launch would make compose see a changed
# configuration and recreate the tunnel under running sessions. Removed once
# no session is left.
RUNDIR="${TMPDIR%/}/avs-run"
PROFILE_SHA=""
EXPECT_V4=""
EXPECT_V6=""
EXIT_HOST=""      # where the tunnel connects
EXIT_PORT=""      # and on which port
TUNNEL_OURS=0   # this invocation started the tunnel that runs now
git_env=()      # the host's git identity, passed to the agent's commits
tty=(-T)        # a terminal for the session when the launcher has one
WATCHER=0       # watches the tunnel's health while an interactive session runs
BROWSER_PID=0   # the temporary browser of the login

say()  { echo "$(basename "$0"): $*" >&2; }
die()  { say "$*"; exit 1; }

# Images are named by a fingerprint of everything that goes into them, so a
# changed pin, lockfile or script means a new image and an old one is never
# reused by mistake. sha256sum where there is one (Linux), shasum elsewhere (a Mac).
# For the tunnel and the base: every file the image is built from, its Dockerfile
# and all that Dockerfile copies from the checkout. test/lint.sh holds each list
# against the COPY lines of its Dockerfile, so that the next file copied in is
# not left out.
if command -v sha256sum >/dev/null 2>&1; then SHA256="sha256sum"; else SHA256="shasum -a 256"; fi
tag_of() { cat "$@" 2>/dev/null | $SHA256 | cut -c1-12; }
TUNNEL_FILES=("$ROOT/tunnel/Dockerfile" "$ROOT/tunnel/entrypoint.sh" "$ROOT/tunnel/avs-iptables" \
  "$ROOT/shared/egress-check.sh" "$ROOT/shared/outbound-types" "$ROOT/shared/endpoint-types")
BASE_FILES=("$ROOT/base/Dockerfile" "$ROOT/base/entrypoint.sh" "$ROOT/shared/egress-check.sh")
TUNNEL_TAG="v$(tag_of "${TUNNEL_FILES[@]}")"
BASE_TAG="v$(tag_of "${BASE_FILES[@]}")"

cleanup() {
  [ "$WATCHER" -ne 0 ] && kill "$WATCHER" 2>/dev/null
  [ "$BROWSER_PID" -ne 0 ] && kill "$BROWSER_PID" 2>/dev/null
  [ -n "$TMPDIR_KIT" ] && rm -rf "$TMPDIR_KIT"
  [ "$(cat "$RUNDIR/starting.lock" 2>/dev/null)" = "$$" ] && rm -f "$RUNDIR/starting.lock"
  # Nothing of the sandbox keeps running because this launcher died on the way.
  if [ "$TUNNEL_OURS" = 1 ] && [ "$(live_sessions)" -eq 0 ]; then
    compose rm -sf tunnel >/dev/null 2>&1 || true
  fi
  # No tunnel, no other launcher building one: the profile copy is not needed.
  if [ "$(tunnel_state)" = absent ] && [ ! -e "$RUNDIR/starting.lock" ]; then rm -rf "$RUNDIR"; fi
  return 0
}
trap cleanup EXIT

# The private directory of this launch, where files that hold a secret live:
# made on demand, removed on exit whatever happens. A directory, not a file:
# one that a killed launch left behind is reaped by the next session.
private_dir() {
  [ -n "$TMPDIR_KIT" ] || { umask 077; TMPDIR_KIT="$(mktemp -d "${TMPDIR%/}/avs.XXXXXX")"; }
  echo "$TMPDIR_KIT"
}

export AVS_ROOT="$ROOT"
export AVS_TUNNEL_TAG="$TUNNEL_TAG" AVS_BASE_TAG="$BASE_TAG"
# The directory the session sees as its project; compose mounts it at
# /host/<the same path>. A session overrides this with its working directory.
export AVS_PROJECT="${AVS_PROJECT:-$ROOT/test/scratch}"
mkdir -p "$AVS_PROJECT" 2>/dev/null || true
# shellcheck disable=SC2155
export AVS_UID="$(id -u)"
# shellcheck disable=SC2155
export AVS_GID="$(id -g)"
# The computer's time zone, for the sessions: from /etc/localtime, or from
# /etc/timezone where the link is not one.
host_tz() {
  local tz
  tz="$(readlink /etc/localtime 2>/dev/null | sed -n 's|.*/zoneinfo/||p')"
  [ -n "$tz" ] || tz="$(cat /etc/timezone 2>/dev/null || true)"
  printf '%s' "${tz:-UTC}"
}
# shellcheck disable=SC2155
export AVS_TZ="$(host_tz)"

# Two compose files may be added to the launcher's own: one for the tools a
# user added (tools.d/, which extends the shape every tool service has), and
# one for the ports a sign-in publishes, for the life of that tunnel only.
AVS_USER_TOOLS=""
[ -f "$ROOT/tools.d/compose.yaml" ] && AVS_USER_TOOLS=1
AVS_LOGIN=""
compose() {
  local -a files=(-f "$ROOT/compose.yaml")
  [ -z "$AVS_USER_TOOLS" ] || files+=(-f "$ROOT/tools.d/compose.yaml")
  [ -z "$AVS_LOGIN" ] || files+=(-f "$RUNDIR/compose.login.yaml")
  docker compose --project-directory "$ROOT" "${files[@]}" "$@"
}

# compose.yaml asks for the exit's address and the profile's file for every
# command, taking everything down included. A stop must not depend on the
# profile being readable: where the real values are not in the environment,
# compose gets stand-ins — nothing is started by the commands that need them.
compose_stand_ins() {
  export AVS_PROFILE_FILE="${AVS_PROFILE_FILE:-/dev/null}" AVS_PROFILE_SHA="${AVS_PROFILE_SHA:-none}" AVS_EXPECT_V4="${AVS_EXPECT_V4:-203.0.113.1}"
}

# What the launcher itself needs on the host.
host_tools_ok() {
  local t
  for t in docker jq curl; do
    command -v "$t" >/dev/null 2>&1 || die "$t is not installed, and the launcher needs it on this computer."
  done
}

docker_ok() {
  docker info >/dev/null 2>&1 || die "Docker is not running, or this user cannot reach its socket. Start Docker and try again."
}

sha256() { $SHA256 "$1" | awk '{print $1}'; }


# Runs a command holding the launcher's lock, so that two launches do not
# build the tunnel at the same time. The lock holds the PID of its owner and
# is treated as stale once that process is gone.
with_lock() { # COMMAND...
  local lock="$RUNDIR/starting.lock" i owner rc
  for _ in $(seq 1 60); do
    if ( set -o noclobber; echo "$$" > "$lock" ) 2>/dev/null; then break; fi
    owner="$(cat "$lock" 2>/dev/null || true)"
    if [ -z "$owner" ] || ! kill -0 "$owner" 2>/dev/null; then rm -f "$lock"; continue; fi
    sleep 1
  done
  [ "$(cat "$lock" 2>/dev/null)" = "$$" ] || die "another launch has held the tunnel's lock for over a minute."
  "$@"
  rc=$?
  rm -f "$lock"
  return "$rc"
}

# Commits the agent makes carry the host's own identity, as if made on the host.
git_identity() {
  local name email
  name="$(git config --global user.name 2>/dev/null || true)"
  email="$(git config --global user.email 2>/dev/null || true)"
  if [ -z "$name" ] || [ -z "$email" ]; then
    say "no user.name or user.email in the global git config: git commit inside the sandbox will fail."
    return 0
  fi
  git_env=(-e "GIT_AUTHOR_NAME=$name" -e "GIT_AUTHOR_EMAIL=$email" -e "GIT_COMMITTER_NAME=$name" -e "GIT_COMMITTER_EMAIL=$email")
}

notify() { # TITLE TEXT — a desktop notification where there is a desktop
  if command -v osascript >/dev/null 2>&1; then
    osascript -e "display notification \"$2\" with title \"$1\"" >/dev/null 2>&1 || true
  elif command -v notify-send >/dev/null 2>&1; then
    notify-send -a agent-vpn-sandbox "$1" "$2" >/dev/null 2>&1 || true
  fi
  return 0
}

# The address the host itself leaves from; empty when it cannot be learned.
host_exit_v4() { curl -4 -s --max-time 8 https://api.ipify.org || true; }

# 0 when the host itself leaves through the exit address (a VPN to the same
# server is on). The exit check then cannot tell the sandbox's tunnel from the
# host's own, and a green report would mean nothing.
host_leaves_through_exit() {
  [ -n "$EXPECT_V4" ] || return 1
  [ "$(host_exit_v4)" = "$EXPECT_V4" ]
}
