#!/bin/bash
# Runs inside the claude tool container: as the unprivileged user, with no
# capabilities, under seccomp/userns.json, in the tunnel's network namespace.
# Checks the tool's own command sandbox as far as it can be checked without an
# account: that bubblewrap builds a sandbox here, and that Claude Code, asked
# by its settings to sandbox its commands, finds everything it needs and says
# so.
#
# What a sandboxed command does — writes inside the workspace, not outside it,
# reaches the network only through the tunnel — is the effect of a session, and
# cannot be produced here: Claude Code has no command that runs one command
# under its sandbox, as `codex sandbox` does (#11).
#
# Usage: test/tools/claude.sh WORKSPACE (a check script of its own; avs verify runs it)
set -u

ws="${1:?workspace path}"

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
last() { printf '%s' "$1" | tail -c 300 | tr '\n' ' '; }

echo "[who]    $(id)"
echo "[claude] $(claude --version 2>&1 | head -n 1)"
echo "[bwrap]  $(bwrap --version 2>&1), $(command -v bwrap || echo missing)"
echo "[socat]  $(command -v socat || echo missing)"

# The same two probes as for Codex CLI: what the tool's sandbox is made of
# works here. Docker masks parts of /proc, so a fresh procfs cannot be mounted
# into a new PID namespace; binding the existing one works.
bwrap --ro-bind / / --dev /dev --proc /proc --unshare-user --unshare-ipc --unshare-net --die-with-parent -- /bin/true 2>/dev/null \
  && ok "system bubblewrap builds a sandbox (proc mounted, pid namespace shared)" || bad "system bubblewrap fails without a pid namespace"
bwrap --ro-bind / / --dev /dev --bind /proc /proc --unshare-all --die-with-parent -- /bin/true 2>/dev/null \
  && ok "system bubblewrap builds a sandbox (pid namespace, existing proc bound)" || bad "system bubblewrap fails with a pid namespace"

# ---- what Claude Code says of its own sandbox ----------------------------------
# `claude sandbox status` reads the settings and prints the posture they ask
# for, and whether it can be had: one JSON line, with no account. In a home of
# its own, so that the tool's own settings are neither read nor changed; and
# with the traffic that is not the model's switched off, as the command
# otherwise asks the vendor for one thing.
probe="$ws/.sandbox-probe"
rm -rf "$probe"; mkdir -p "$probe/.claude"
posture() { HOME="$probe" CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude sandbox status 2>/dev/null | tail -n 1; }
says() { posture | jq -e "$1" >/dev/null 2>&1; }

# The dependency that the image lacked once: enabled in the settings, the
# sandbox has to be had, with nothing missing.
printf '%s\n' '{"sandbox":{"enabled":true,"allowUnsandboxedCommands":false}}' > "$probe/.claude/settings.json"
out="$(posture)"
if says '(.supported == true) and (.enabled == true) and (.enabledSource == "settings") and (.unavailableReason == null) and (.strictMode == true)'; then
  ok "with the sandbox enabled in its settings, Claude Code reports it enabled, strict, and nothing missing"
else
  bad "the sandbox enabled in its settings: $(printf '%s' "$out" | jq -r '"enabled \(.enabled), \(.unavailableReason // "nothing missing")"' 2>/dev/null || last "$out")"
fi

# With no setting, nothing sandboxes a session that did not ask for it.
rm -f "$probe/.claude/settings.json"
out="$(posture)"
if says '(.enabled == false) and (.enabledSource == "off")'; then
  ok "with no setting, the sandbox is off, as Claude Code ships it"
else
  bad "with no setting: $(last "$out")"
fi
rm -rf "$probe"

echo "  note  whether a sandboxed command writes inside the workspace and not outside it needs a session, so an account (#11)"
echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
