#!/usr/bin/env bash
# The launcher itself: the life of the tunnel, cleanup after a crash, the
# agent's git identity, the limits of the container. Needs Docker and the
# exit profile; no account. Takes several minutes: Docker marks a tunnel
# unhealthy only after two failed checks.
#   test/launcher.sh [TOOL]
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

CS="$AVS_ROOT/agent-vpn-sandbox"
EXIT="$AVS_EXPECT_V4"      # the address the outside world must see
HOST_IP="$AVS_EXIT_HOST"   # the server the tunnel connects to
RUNDIR="${TMPDIR%/}/avs-run"
WS="$AVS_ROOT/test/scratch"
TOOL="${1:-codex}"
dir="${dir:-}"   # the test directory lib/env.sh made
mkdir -p "$WS"

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
log() { echo "== $* ($(date +%H:%M:%S))"; }
oneoffs() { docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.oneoff=True"; }
tid()     { docker inspect -f '{{.Id}}' "$TUNNEL" 2>/dev/null; }
health()  { docker inspect -f '{{.State.Health.Status}}' "$TUNNEL" 2>/dev/null; }
wait_for() { # SECONDS COMMAND-STRING — true once the command succeeds
  local n="$1" cmd="$2"
  for _ in $(seq 1 "$n"); do
    if eval "$cmd"; then return 0; fi
    sleep 1
  done
  return 1
}
in_session() { docker exec "$1" sh -c "$2" 2>/dev/null; }

launchers=()
cleanup() {
  local p ids
  for p in ${launchers[@]+"${launchers[@]}"}; do kill "$p" 2>/dev/null; done
  ids=$(oneoffs); [ -n "$ids" ] && docker rm -f $ids >/dev/null 2>&1
  docker rm -f "$TUNNEL" >/dev/null 2>&1
  rm -rf "$RUNDIR" "$dir/profile-modified.json" "$dir/link-bin" "$dir/prefix"
  return 0
}
trap cleanup EXIT

# Starts a session that runs a command in the sandbox and stays for a while;
# the launcher runs in the background. Prints the session's container.
start_session() { # COMMAND-FOR-THE-SHELL
  "$CS" shell "$TOOL" -c "$1" </dev/null >/dev/null 2>&1 &
  launchers+=($!)
  wait_for 150 'test "$(oneoffs | wc -l | tr -d " ")" -ge 1' || return 1
  oneoffs | head -n 1
}
# A launch that must fail; prints its message (empty when it did not fail).
failing_launch() { # COMMAND [ENV=VALUE...]
  local out rc=0
  out=$(env ${2:+"${@:2}"} "$CS" shell "$TOOL" -c "$1" 2>&1 </dev/null) || rc=$?
  if [ "$rc" -ne 0 ]; then printf '%s' "$out"; fi
  return 0
}
healthy() { wait_for 150 'test "$(health)" = healthy'; }
label()   { docker inspect -f "{{index .Config.Labels \"$1\"}}" "$TUNNEL" 2>/dev/null; }

log "a project path with a colon is refused"
mkdir -p "$WS/a:b"
out=$(cd "$WS/a:b" && "$CS" run "$TOOL" --version 2>&1); rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "colon"; then ok "refused with a message, nothing started"; else bad "expected a refusal, got exit $rc: $(printf '%s' "$out" | tail -n 1)"; fi
rm -rf "$WS/a:b"

log "a link to the launcher, and install.sh beside it"
bin="$dir/link-bin"; prefix="$dir/prefix"; mkdir -p "$bin" "$prefix/bin"
ln -sfn "$AVS_ROOT/agent-vpn-sandbox" "$bin/avs"
out="$("$bin/avs" tools list 2>&1 </dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '^codex '; then ok "the launcher runs through a link, and finds its own lib/"
else bad "through a link (exit $rc): $(printf '%s' "$out" | tail -n 1)"; fi
before="$($SHA256 "$AVS_ROOT/agent-vpn-sandbox")"
ln -sfn "$AVS_ROOT/agent-vpn-sandbox" "$prefix/bin/avs"
out="$(cd "$AVS_ROOT" && PREFIX="$prefix" ./install.sh 2>&1 </dev/null)"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "is a link" && [ "$($SHA256 "$AVS_ROOT/agent-vpn-sandbox")" = "$before" ]; then
  ok "install.sh refuses to write a shim over a link: the launcher is intact"
else bad "install.sh over a link (exit $rc): $(printf '%s' "$out" | tail -n 1)"; fi
rm -f "$prefix/bin/avs"
out="$(cd "$AVS_ROOT" && PREFIX="$prefix" ./install.sh 2>&1 </dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$("$prefix/bin/avs" tools list 2>&1 </dev/null | head -n 1 | cut -c1-5)" = "TOOL " ]; then
  ok "with the link gone, the shims are installed, and the shim runs"
else bad "install.sh without the link (exit $rc): $(printf '%s' "$out" | tail -n 1)"; fi
rm -rf "$bin" "$prefix"

log "a refused 'profile set' leaves nothing behind"
# What the temporary directory holds of the launcher's before and after: a
# private directory (avs.XXXXXX) or a file of the profile, of an import, of a configuration.
leftovers() { find "${TMPDIR%/}" -maxdepth 1 \( -name 'avs.??????' -o -name 'avs-profile.??????' -o -name 'avs-import.??????' -o -name 'avs-config.??????' \) 2>/dev/null | wc -l | tr -d ' '; }
n="$(leftovers)"
out="$(AVS_PROFILE_JSON="$AVS_PROFILE_FILE" "$CS" profile set < "$AVS_ROOT/examples/profiles/trojan.json" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "AVS_PROFILE_JSON is set" && [ "$(leftovers)" = "$n" ]; then
  ok "refused, and no copy of the profile stays in the temporary directory"
else bad "profile set (exit $rc): $(printf '%s' "$out" | tail -n 1); leftovers before $n, after $(leftovers)"; fi

log "the session: limits, read-only root, git identity, the project directory"
name="$(git config --global user.name)"; email="$(git config --global user.email)"
rm -f "$WS/from-the-session.txt"
out=$(cd "$WS" && "$CS" shell "$TOOL" -c '
  touch /usr/x 2>/dev/null && echo "rootfs writable" || echo "rootfs readonly"
  echo "pids $(cat /sys/fs/cgroup/pids.max) memory $(cat /sys/fs/cgroup/memory.max)"
  echo "project $(pwd)"
  echo written > from-the-session.txt
  echo x > "$HOME/.avs-from-codex"   # for the check of a home volume per tool
  cd /tmp && rm -rf r && git init -q r && cd r && git commit -q --allow-empty -m x && git log -1 --format="commit by %an <%ae>"
' 2>&1 </dev/null)
printf '%s\n' "$out" | grep -q "rootfs readonly"              && ok "the root filesystem is read-only"             || bad "the root filesystem is writable"
printf '%s\n' "$out" | grep -q "pids 2048 memory 2147483648"   && ok "pids_limit 2048, mem_limit 2g"                 || bad "limits: $(printf '%s\n' "$out" | grep '^pids')"
printf '%s\n' "$out" | grep -q "project /host$WS"              && ok "the project is mounted at /host/<its path>"    || bad "project path: $(printf '%s\n' "$out" | grep '^project')"
[ "$(cat "$WS/from-the-session.txt" 2>/dev/null)" = "written" ] && ok "a file written inside is on the host"         || bad "the file written inside did not appear on the host"
if [ -z "$name" ] || [ -z "$email" ]; then
  echo "  skip  the host has no global git identity (nothing to carry)"
elif printf '%s\n' "$out" | grep -qF "commit by $name <$email>"; then ok "the agent's commit carries the host's identity"
else bad "git identity: $(printf '%s\n' "$out" | grep '^commit')"; fi
if [ -z "$(oneoffs)" ] && [ -z "$(tid)" ] && [ ! -e "$RUNDIR" ]; then ok "nothing is left after the session"; else bad "something is left after the session"; fi
rm -f "$WS/from-the-session.txt"

log "a session from a terminal"
# A terminal without a person: `script` gives the command a pty and passes the
# exit status through. BSD script (a Mac) takes the command as its arguments,
# util-linux's takes one string for -c (no argument may hold a space, then).
with_a_terminal() { # COMMAND...
  if [ "$(uname -s)" = Darwin ]; then script -q /dev/null "$@" </dev/null; else script -qec "$*" /dev/null </dev/null; fi
}
if command -v script >/dev/null 2>&1; then
  out="$(cd "$WS" && "$CS" shell "$TOOL" -c tty 2>&1 </dev/null | tr -d '\r')"; rc=$?
  # `tty` exits with 1 when there is none: the output is what is checked.
  if printf '%s' "$out" | grep -qx 'not a tty'; then ok "without a terminal, the session has none"
  else bad "a session without a terminal (exit $rc): $(printf '%s' "$out" | tail -n 1)"; fi
  out="$(cd "$WS" && with_a_terminal "$CS" shell "$TOOL" -c tty 2>&1 | tr -d '\r')"; rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '/dev/pts/'; then ok "from a terminal, the session gets one (/dev/pts/N), with the watcher beside it"
  else bad "a session from a terminal (exit $rc): $(printf '%s' "$out" | tail -n 1)"; fi
else
  echo "  skip  no 'script' here: the session from a terminal is not run"
fi

log "the tunnel is never recreated under a running session"
A=$(start_session 'sleep 420') || bad "could not start session A"
healthy && ok "session A runs over a healthy tunnel" || bad "no healthy tunnel for session A"
# The tunnel's last exit check, as a person reads it in `status`: what the
# inspect template prints ends with an empty line, and the last line taken as it
# is showed nothing (#54).
last="$("$CS" status "$TOOL" 2>/dev/null | sed -n 's/^  last exit check: //p')"
if printf '%s' "$last" | grep -q 'egress: ok'; then ok "status names the tunnel's last exit check"
else bad "status shows no last exit check over a healthy tunnel: '$last'"; fi
id0=$(tid)
msg=$(failing_launch true)
if [ -z "$msg" ] && [ "$(tid)" = "$id0" ]; then ok "a second launch reuses the tunnel, the container is the same"; else bad "a second launch: ${msg:-the tunnel was recreated}"; fi

# The same profile in other bytes: another meaning would be another exit.
mod="$dir/profile-modified.json"
( umask 077
  if cmp -s <(jq -c . "$AVS_PROFILE_FILE") "$AVS_PROFILE_FILE"; then jq . "$AVS_PROFILE_FILE" > "$mod"; else jq -c . "$AVS_PROFILE_FILE" > "$mod"; fi )
msg=$(failing_launch true "AVS_PROFILE_JSON=$mod")
if [ -z "$msg" ] && [ "$(tid)" = "$id0" ]; then ok "a changed profile is not applied under a running session"; else bad "a changed profile under a session: ${msg:-the tunnel was recreated}"; fi

docker exec "$TUNNEL" avs-iptables -I OUTPUT 1 -d "$HOST_IP" -j DROP
if wait_for 180 'test "$(health)" = unhealthy'; then ok "the tunnel became unhealthy (the exit server dropped inside the namespace)"; else bad "the tunnel did not become unhealthy"; fi
msg=$(failing_launch true AVS_TUNNEL_WAIT=10)
if printf '%s' "$msg" | grep -q "did not confirm its exit within 10 s" && [ "$(tid)" = "$id0" ] && docker inspect -f '{{.State.Running}}' "$A" 2>/dev/null | grep -q true; then
  ok "a launch under an unhealthy tunnel waits, then fails, and leaves the tunnel and the session alone"
else
  bad "under an unhealthy tunnel: ${msg:-no failure}; tunnel same: $([ "$(tid)" = "$id0" ] && echo yes || echo no)"
fi
docker exec "$TUNNEL" avs-iptables -D OUTPUT -d "$HOST_IP" -j DROP
if healthy; then ok "the tunnel recovered"; else bad "the tunnel did not recover"; fi
[ "$(in_session "$A" "curl -s --max-time 15 $AVS_PROBE_URL")" = "$EXIT" ] && ok "session A still leaves through the exit" || bad "session A lost its network"
docker rm -f "$A" >/dev/null 2>&1
if wait_for 90 'test -z "$(tid)"'; then ok "the tunnel went away with its last session"; else bad "the tunnel stayed after the last session"; fi

# The session only has to outlive the look at the tunnel's label below.
( export AVS_PROFILE_JSON="$mod"; "$CS" shell "$TOOL" -c 'sleep 10' </dev/null >/dev/null 2>&1 ) &
pidmod=$!; launchers+=("$pidmod")
healthy || bad "the tunnel with the changed profile did not become healthy"
want="$($SHA256 "$mod" | awk '{print $1}')"
if [ "$(label avs.profile-sha)" = "$want" ]; then ok "with no session left, the changed profile is served by a new tunnel"; else bad "the changed profile was not applied once no session was left"; fi
wait "$pidmod" 2>/dev/null
rm -f "$mod"

log "a tool the user brings: built on its first run, and named in its command"
# The profile reaches the launcher the way it reaches a person's: loaded by
# the launcher itself. The variables this library exports would hide #21.
as_a_person() { env -u AVS_PROFILE_FILE -u AVS_PROFILE_SHA -u AVS_EXPECT_V4 -u AVS_EXPECT_V6 AVS_PROFILE_JSON="$AVS_PROFILE_FILE" "$@"; }
cat > "$WS/toy.sh" <<'EOF'
TOOL_NAME="Toy"
TOOL_BIN="toy"
TOOL_EXEC="toy"
TOOL_STATE="/home/dev/.toy"
TOOL_CONFIG="/home/dev/.toyrc"
TOOL_INSTALL="printf '#!/bin/sh\necho toy 1.0\n' > /usr/local/bin/toy && chmod 0755 /usr/local/bin/toy"
EOF
# The toy's configuration file sits directly in the home: the directory of it
# is the home itself, which is every tool's, and what copies a tool's state
# into its own volume must leave it alone (#58). The shared home volume of an
# earlier version has the toy's state in it, and another tool's: a runner has
# none, so the test makes one. Where there is one, it is the user's, and it is
# not touched.
old_home_ours=0
if ! docker volume inspect "$PROJECT-home" >/dev/null 2>&1; then
  docker run --rm --network none --user "$(id -u):$(id -g)" -v "$PROJECT-home:/home/dev" --entrypoint sh "avs/base:$BASE_TAG" \
    -c 'mkdir -p /home/dev/.toy /home/dev/.not-the-toy && echo t > /home/dev/.toy/token && echo c > /home/dev/.toyrc && echo x > /home/dev/.not-the-toy/secret' && old_home_ours=1
fi
"$CS" tools add "$WS/toy.sh" >/dev/null 2>&1
for img in $(docker images --format '{{.Repository}}:{{.Tag}}' avs/toy); do docker rmi -f "$img" >/dev/null 2>&1; done
# A tool's definition is read on its own: a field its file does not set stays
# unset, whoever was loaded before it — what copies a tool's account into its own
# home volume takes what TOOL_STATE names. The TOOL_* variables after
# `tool_load toy` are the same ones as after it alone.
another="$(tool_load "$TOOL"; tool_load toy; printf '%s\n' "${!TOOL_@}" | sort)"
alone="$(tool_load toy; printf '%s\n' "${!TOOL_@}" | sort)"
if [ -n "$alone" ] && [ "$another" = "$alone" ]; then ok "a tool's definition inherits nothing from the tool loaded before it"
else bad "fields of $TOOL are still set after loading the toy tool: $(comm -13 <(printf '%s\n' "$alone") <(printf '%s\n' "$another") | tr '\n' ' ')"; fi
out=$(cd "$WS" && as_a_person "$CS" shell toy -c 'toy && [ ! -e "$HOME/.avs-from-codex" ] && echo "a home of its own"' 2>&1 </dev/null); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qx 'toy 1.0' && printf '%s' "$out" | grep -qx 'a home of its own'; then
  ok "built on its first run, the tool answers in its image, and its home volume is not $TOOL's"
else bad "the first run of a tool the user brings (exit $rc): $(printf '%s' "$out" | grep -v 'already exists' | tail -n 1)"; fi
# The path that is the home itself is no failure to copy from, wherever there
# is a home of an earlier version to copy from (#58).
case "$out" in
  *"was not copied"*) bad "the toy's state was said not to be copied, with a configuration file directly in the home: $(printf '%s' "$out" | grep 'was not copied' | tail -n 1 | cut -c1-110)" ;;
  *) ok "a configuration file directly in the home is no failure: the home itself is left alone" ;;
esac
out=$(cd "$WS" && as_a_person "$CS" exec toy "built" 2>&1 </dev/null); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qx 'toy 1.0'; then ok "the unattended form names the tool: avs exec runs"
else bad "avs exec of a tool the user brings (exit $rc): $(printf '%s' "$out" | grep -v 'already exists' | tail -n 1)"; fi
out=$(cd "$WS" && as_a_person "$CS" run toy --version 2>&1 </dev/null); rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qx 'toy 1.0'; then ok "the tool's own arguments reach it"
else bad "the arguments of a tool (exit $rc): $(printf '%s' "$out" | grep -v 'already exists' | tail -n 1)"; fi
if [ "$old_home_ours" = 1 ]; then
  img="avs/toy:$(tool_tag toy)"
  if [ "$(docker run --rm --network none -v "avs-home-toy:/home/dev:ro" --entrypoint sh "$img" -c 'cat /home/dev/.toy/token' 2>/dev/null)" = t ] \
     && [ "$(docker run --rm --network none -v "$PROJECT-home:/home/dev:ro" --entrypoint sh "avs/base:$BASE_TAG" -c 'cat /home/dev/.toy/token' 2>/dev/null)" = t ]; then
    ok "the tool's own home starts as a copy of its state in the shared home of an earlier version, which stays as it was"
  else bad "the state of the tool was not copied from the shared home volume, or that one was changed"; fi
  # And nothing else is: neither the shared home whole under old/ — what the
  # copy would come to, did the path that is the home itself get taken — nor
  # another tool's.
  clean="$(docker run --rm --network none -v "avs-home-toy:/home/dev:ro" --entrypoint sh "$img" -c '[ ! -e /home/dev/old ] && [ ! -e /home/dev/.not-the-toy ] && echo clean' 2>/dev/null)"
  if [ "$clean" = clean ]; then ok "a path that is the home itself copies nothing: neither the shared home whole, nor another tool's state"
  else bad "the home volume of the toy holds what is not its own: $(docker run --rm --network none -v "avs-home-toy:/home/dev:ro" --entrypoint sh "$img" -c 'ls -A /home/dev | tr "\n" " "' 2>/dev/null)"; fi
  docker volume rm "$PROJECT-home" >/dev/null 2>&1
fi
"$CS" tools remove toy >/dev/null 2>&1
docker volume rm avs-home-toy >/dev/null 2>&1
rm -f "$WS/toy.sh"

log "'avs down' from a person's shell, without the profile's values in the environment"
# compose.yaml asks for the exit's address and the profile's file even to take
# everything down, and the tests export them to every launcher they start — so
# `down`, the one command that does not load the profile first, was never seen
# saying the sandbox was down while it ran. A person's shell has none of them.
start_session 'sleep 300' >/dev/null || bad "no session for the 'down' check"
healthy || bad "no healthy tunnel (the 'down' check)"
out="$(as_a_person "$CS" down 2>&1 </dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$(oneoffs)" ] && [ -z "$(tid)" ] && printf '%s' "$out" | grep -q '^The sandbox is down'; then
  ok "'avs down' takes the tunnel and the session down, with none of the profile's values in the environment"
else
  bad "avs down as a person (exit $rc): $(printf '%s' "$out" | tail -n 1); tunnel $([ -n "$(tid)" ] && echo 'still there' || echo gone), sessions $(oneoffs | wc -l | tr -d ' ')"
  ids=$(oneoffs); [ -n "$ids" ] && docker rm -f $ids >/dev/null 2>&1
  sb_compose down --remove-orphans >/dev/null 2>&1 || true
fi

log "what a crash leaves behind"
sb_tunnel_up >/dev/null 2>&1; idA=$(tid)
docker stop "$TUNNEL" >/dev/null 2>&1
stale=$(mktemp -d "${TMPDIR%/}/avs.XXXXXX"); touch -t 202001010000 "$stale"
msg=$(failing_launch true)
if [ -z "$msg" ] && [ "$(tid)" != "$idA" ]; then ok "a stopped tunnel is replaced by a fresh one"; else bad "a stopped tunnel: $msg"; fi
[ ! -e "$stale" ] && ok "a stale temporary directory is removed" || bad "a stale temporary directory is still there"

sb_tunnel_up >/dev/null 2>&1; idB=$(tid)
"$CS" shell "$TOOL" -c 'sleep 60' </dev/null >/dev/null 2>&1 &
pB=$!; launchers+=("$pB")
if ! wait_for 150 'test "$(oneoffs | wc -l | tr -d " ")" -ge 1'; then bad "no session over the young tunnel"; fi
# Compared while the session is alive: after it the tunnel is gone by design.
if [ "$(tid)" = "$idB" ]; then ok "a young tunnel without sessions is reused, not reaped"; else bad "a young tunnel: $([ -n "$(tid)" ] && echo replaced || echo gone)"; fi
kill "$pB" 2>/dev/null
ids=$(oneoffs); [ -n "$ids" ] && docker rm -f $ids >/dev/null 2>&1
wait "$pB" 2>/dev/null

C=$(start_session 'rm -f "$HOME/.avs-from-codex"; sleep 300'); pid=${launchers[${#launchers[@]}-1]}
healthy || bad "no healthy tunnel (killed launcher case)"
idC=$(tid)
kill -9 "$pid" 2>/dev/null
sleep 3
if [ "$(tid)" = "$idC" ]; then ok "SIGKILL of the launcher leaves the tunnel and the session running (fail-closed, not dead)"; else bad "after SIGKILL of the launcher the tunnel is gone"; fi
docker rm -f "$C" >/dev/null 2>&1
log "  waiting for the leftover tunnel to count as old ($((${AVS_STALE_AFTER:-120} + 5)) s)"
sleep "$((${AVS_STALE_AFTER:-120} + 5))"
stale=$(mktemp -d "${TMPDIR%/}/avs.XXXXXX"); touch -t 202001010000 "$stale"
msg=$(failing_launch true)
if [ -z "$msg" ] && [ "$(tid)" != "$idC" ]; then ok "an old tunnel without sessions is replaced"; else bad "an old tunnel without sessions: $msg"; fi
[ ! -e "$stale" ] && ok "and the stale temporary directory is removed" || bad "the stale temporary directory is still there"

if [ -z "$(oneoffs)" ] && [ -z "$(tid)" ] && [ ! -e "$RUNDIR" ]; then ok "nothing of the sandbox is left running"; else bad "something of the sandbox is left running"; fi
echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
