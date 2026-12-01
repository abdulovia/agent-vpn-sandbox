#!/bin/bash
# Runs inside the codex tool container: as the unprivileged user, with no
# capabilities, under seccomp/userns.json, in the tunnel's network namespace.
# Checks that Codex's own command sandbox works by looking at effects, not at
# exit codes: a sandboxed command must write inside the workspace, must not
# write outside it, and must reach the network only through the tunnel.
#
# `codex sandbox` applies an explicit profile, so the checks use Codex's
# built-in ":workspace" (workspace-write, no network) for the filesystem
# effects and a throw-away named profile with the network on for the network
# effect. A real session takes its rights from the image's default config, which is
# workspace-write with the network on; that is verified with an account.
#
# Usage: test/tools/codex.sh WORKSPACE (a check script of its own; avs verify runs it)
set -u

want4="${AVS_EXPECT_V4:-}"
ws="${1:?workspace path}"

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
last() { printf '%s' "$1" | tail -c 300 | tr '\n' ' '; }

echo "[who]    $(id)"
echo "[codex]  $(codex --version 2>&1 | head -n 1)"
echo "[bwrap]  $(bwrap --version 2>&1), $(command -v bwrap)"

# A plain unshare is refused on a Linux that confines unprivileged user
# namespaces (Ubuntu's AppArmor, for one) while bubblewrap itself is allowed
# there: what matters is the sandbox below, so this is a note, not a check.
unshare -Ur true 2>/dev/null && echo "  note  a plain user namespace can be created" || echo "  note  a plain user namespace is refused here; bubblewrap is what counts"

# Docker masks parts of /proc, so a fresh procfs cannot be mounted into a new
# PID namespace ("bwrap: Can't mount proc"); binding the existing one works,
# and Codex's own preflight falls back to that.
bwrap --ro-bind / / --dev /dev --proc /proc --unshare-user --unshare-ipc --unshare-net --die-with-parent -- /bin/true 2>/dev/null \
  && ok "system bubblewrap builds a sandbox (proc mounted, pid namespace shared)" || bad "system bubblewrap fails without a pid namespace"
bwrap --ro-bind / / --dev /dev --bind /proc /proc --unshare-all --die-with-parent -- /bin/true 2>/dev/null \
  && ok "system bubblewrap builds a sandbox (pid namespace, existing proc bound)" || bad "system bubblewrap fails with a pid namespace"

# ---- filesystem effects under Codex's built-in workspace profile ------------
sb() { ( cd "$ws" && codex sandbox -P :workspace -C "$ws" -- "$@" ) 2>&1; }

rm -f "$ws/inside.txt"
out=$(sb sh -c 'echo written > inside.txt'); rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$ws/inside.txt" 2>/dev/null)" = "written" ]; then
  ok "sandboxed command ran and wrote into the workspace"
else
  bad "sandboxed command in the workspace: exit $rc, file $([ -e "$ws/inside.txt" ] && echo present || echo missing): $(last "$out")"
fi
rm -f "$ws/inside.txt"

# The target must be a place the container user could write to without the
# sandbox (HOME), otherwise the refusal would prove nothing.
outside="$HOME/avs-probe"
out=$(sb sh -c "echo x > '$outside' 2>&1; echo rc=\$?"); rc=$?
if [ -e "$outside" ]; then
  bad "sandboxed command WROTE to $outside (exit $rc): $(last "$out")"; rm -f "$outside"
elif printf '%s' "$out" | grep -q 'rc=[1-9]'; then
  ok "write to HOME denied by the sandbox: $(last "$out")"
else
  bad "write to HOME: no refusal was reported (exit $rc): $(last "$out")"
fi

out=$(sb sh -c 'cat /etc/hostname'); rc=$?
[ "$rc" -eq 0 ] && [ -n "$out" ] && ok "reading the system works" || bad "reading the system: exit $rc: $(last "$out")"

out=$(sb sh -c 'echo t > /tmp/avs-probe 2>&1 && cat /tmp/avs-probe'); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "t" ] && ok "writing to /tmp works" || bad "writing to /tmp: exit $rc: $(last "$out")"
rm -f /tmp/avs-probe

out=$(sb curl -s --max-time 6 https://api.ipify.org 2>&1); rc=$?
[ -z "$out" ] && ok "network is closed under the :workspace profile, as that profile says" || bad "network open under :workspace"

# ---- network effect under a sandboxed profile with the network on ----------
# CODEX_HOME may not live under /tmp: Codex refuses to create helper binaries
# there.
probe_home="$HOME/.codex-verify"
rm -rf "$probe_home"; mkdir -p "$probe_home"
cat > "$probe_home/config.toml" <<'EOF'
default_permissions = "avs-verify"

[permissions.avs-verify]
description = "throw-away profile for the checks: read-only, network on"
filesystem = { "/" = "read" }
network = { enabled = true }
EOF
echo_url="${AVS_ECHO_V4%% *}"; echo_url="${echo_url:-https://api.ipify.org}"   # the tests name their own echo
got=$( cd "$ws" && CODEX_HOME="$probe_home" codex sandbox -P avs-verify -C "$ws" -- curl -s --max-time 20 "$echo_url" 2>/dev/null )
if [ -n "$got" ]; then
  [ "$got" = "$want4" ] && ok "network from a sandboxed command leaves through the exit" \
                        || bad "network from a sandboxed command: unexpected exit address"
else
  bad "network from a sandboxed command is closed (expected the exit address)"
fi
out=$( cd "$ws" && CODEX_HOME="$probe_home" codex sandbox -P avs-verify -C "$ws" -- sh -c "echo x > '$outside' 2>&1; echo rc=\$?" 2>&1 )
[ -e "$outside" ] && { bad "sandboxed command WROTE to $outside under the network profile"; rm -f "$outside"; } \
                    || ok "the network profile is sandboxed too (write to HOME refused: $(last "$out"))"
rm -rf "$probe_home"

echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
