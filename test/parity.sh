#!/usr/bin/env bash
# The Go launcher against the shell one, command by command (#31): the same
# command from both, the same checkout and the same profile, and the output
# equal, byte for byte — until the day the Go launcher takes the shell one's
# place (#34). Needs Go and Docker, and the exit profile where the launcher
# finds it (or AVS_PROFILE_JSON). Nothing of the profile is printed: a
# difference is shown with every address masked. `down` is compared only while
# nothing of the sandbox runs, as it would stop it.
#   test/parity.sh [TOOL]
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
tool="${1:-}"
dir="$(mktemp -d "${TMPDIR:-/tmp}/avs-parity.XXXXXX")"
bin="$PWD/avs-go"
trap 'rm -rf "$dir" "$bin"' EXIT

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
# Every address, the exit's included, as one word.
mask() { sed -E 's/([0-9]{1,3}\.){3}[0-9]{1,3}/<address>/g; s/[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}/<address>/g'; }

command -v go >/dev/null 2>&1 || { echo "parity.sh: go is not installed, and it builds the launcher" >&2; exit 2; }
# In the checkout, where the binary finds compose.yaml beside itself.
go build -o "$bin" ./cmd/avs-go || { echo "parity.sh: go build failed" >&2; exit 2; }

compare() { # COMMAND — both launchers, the same arguments
  local shell_rc go_rc
  ./agent-vpn-sandbox "$@" >"$dir/shell.out" 2>"$dir/shell.err"; shell_rc=$?
  "$bin" "$@" >"$dir/go.out" 2>"$dir/go.err"; go_rc=$?
  if [ "$shell_rc" -eq "$go_rc" ] && cmp -s "$dir/shell.out" "$dir/go.out" && cmp -s "$dir/shell.err" "$dir/go.err"; then
    ok "$*: the same output and exit status ($shell_rc)"
  else
    bad "$*: the output or the exit status differs (shell $shell_rc, go $go_rc)"
    diff "$dir/shell.out" "$dir/go.out" | head -n 20 | sed 's/^/    /' | mask
    if ! cmp -s "$dir/shell.err" "$dir/go.err"; then
      echo "    stderr of the shell launcher: $(head -n 3 "$dir/shell.err" | tr '\n' ' ' | mask)"
      echo "    stderr of the Go launcher:    $(head -n 3 "$dir/go.err" | tr '\n' ' ' | mask)"
    fi
  fi
}

echo "== the Go launcher against the shell one, from $PWD"
compare status $tool
compare doctor $tool
if [ -z "$(docker ps -aq --filter label=com.docker.compose.project=avs 2>/dev/null)" ]; then
  compare down
else
  echo "  skipped  down: the sandbox is running, and the command would stop it"
fi

echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
