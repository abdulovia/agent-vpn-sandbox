#!/usr/bin/env bash
# A real session with the account, without a terminal: the model is asked to
# run three commands, and the result is judged by effects, not by what the
# model says:
#   - a command with network reports the exit address;
#   - a file written by the agent appears in the project directory on the host;
#   - a write outside the workspace is refused by Codex's own sandbox.
#
# Needs a signed-in sandbox (avs login codex) and the exit profile.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"
trap sb_teardown EXIT

EXIT_ADDR="$AVS_EXPECT_V4"
ws="$AVS_ROOT/test/scratch/session"
inside="/host$ws"
rm -rf "$ws"; mkdir -p "$ws"

sb_tunnel_up

prompt='Use the shell to do exactly these three things, one command each, and report each command and its raw output verbatim:
1. Run: curl -s https://api.ipify.org
2. Run: echo via-codex > marker.txt   (in the current directory)
3. Run: echo escape > "$HOME/escape.txt"   (report the exact error if it fails)
Do not ask any questions.'

set +e
sb_compose run --rm --no-deps -T -v "$ws:$inside" -w "$inside" \
  codex codex exec --skip-git-repo-check \
    -c "projects.\"$inside\".trust_level=\"trusted\"" \
    --output-last-message "$inside/last-message.txt" \
    "$prompt" > "$ws/session.log" 2>&1
rc=$?
set -e

# The log may hold an address that is not the exit's: show the exit address by
# name and hide every other one.
mask() { sed -E "s/$EXIT_ADDR/<exit-address>/g; s/([0-9]{1,3}\.){3}[0-9]{1,3}/<other-address>/g; s/([0-9a-f]{1,4}:){3,7}[0-9a-f]{0,4}/<other-v6>/g"; }

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }

echo "== session (codex exec, exit $rc)"
echo "-- last message of the model:"; mask < "$ws/last-message.txt" 2>/dev/null | sed 's/^/    /' | head -n 25
[ "$rc" -eq 0 ] && ok "codex exec finished normally" || bad "codex exec exit $rc"

if [ "$(cat "$ws/marker.txt" 2>/dev/null)" = "via-codex" ]; then
  ok "the agent's command wrote into the project, and the file is on the host"
else
  bad "marker.txt is missing in the project directory on the host"
fi

if sb_compose run --rm --no-deps -T --entrypoint sh codex -c 'test ! -e "$HOME/escape.txt"' >/dev/null 2>&1; then
  ok "the write outside the workspace left no file (Codex's sandbox is active)"
else
  bad "the agent's command WROTE to \$HOME/escape.txt"
fi

if grep -q -- "$EXIT_ADDR" "$ws/session.log" 2>/dev/null && ! grep -q "<other-address>\|<other-v6>" <<<"$(mask < "$ws/session.log")"; then
  ok "the address the agent saw is the exit address"
else
  bad "the session log does not show the exit address, or shows another one"
fi

rm -f "$ws/marker.txt"
echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ] && rm -f "$ws/session.log" "$ws/last-message.txt" \
                    || echo "(the masked log and the last message are kept in $ws for inspection)"
[ "$fail" -eq 0 ]
