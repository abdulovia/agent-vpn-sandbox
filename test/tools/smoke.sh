#!/bin/bash
# Runs inside a tool container, through the real entrypoint: the tool itself
# starts, and the tools a project needs work in the sandbox, with every
# download going through the tunnel. No account. The workspace is a bind mount
# from the host, as a real project directory is.
#
# Usage: test/tools/smoke.sh WORKSPACE TOOL_BIN TOOL_HELP_ARGS
set -u

ws="${1:?workspace path}"
bin="${2:?the command of the tool}"
help_args="${3:---version}"
cd "$ws" || exit 2
pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }
try() { # LABEL COMMAND...
  local label="$1" s out rc
  shift
  s=$(date +%s)
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then ok "$label ($(( $(date +%s) - s ))s)"
  else bad "$label: exit $rc: $(printf '%s' "$out" | tail -n 1 | cut -c1-110)"; fi
}

echo "[tool] $bin: $($bin $help_args 2>&1 | head -n 1 | cut -c1-80)"
try "$bin $help_args" "$bin" $help_args
# A download through a tunnel can hiccup once: the package managers are tried
# again after a pause (they are idempotent).
try_net() { # LABEL COMMAND...
  local label="$1" s out rc
  shift
  s=$(date +%s)
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then sleep 3; out=$("$@" 2>&1); rc=$?; fi
  if [ "$rc" -eq 0 ]; then ok "$label ($(( $(date +%s) - s ))s)"
  else bad "$label: exit $rc: $(printf '%s' "$out" | tail -n 1 | cut -c1-110)"; fi
}

echo "[tools] git $(git --version | cut -d' ' -f3), node $(node --version), npm $(npm --version), go $(go version | cut -d' ' -f3), python3 $(python3 --version 2>&1)"

try "git clone (GitHub through the tunnel)" git clone --depth 1 -q https://github.com/octocat/Hello-World.git
[ -f Hello-World/README ] && ok "the clone is a real checkout" || bad "the clone has no files"

mkdir npm && cd npm || exit 2
npm init -y >/dev/null 2>&1
try_net "npm install (registry through the tunnel, on the bind mount)" npm install --no-audit --no-fund left-pad@1.3.0
node -e "require('left-pad')" && ok "node loads the installed package" || bad "node cannot load the installed package"
cd "$ws" || exit 2

mkdir go && cd go || exit 2
go mod init tools >/dev/null 2>&1
try_net "go get (module proxy through the tunnel)" go get github.com/pkg/errors@v0.9.1
cat > main.go <<'EOG'
package main

import "github.com/pkg/errors"

func main() { _ = errors.New("x") }
EOG
try "go build" go build -o /dev/null .
cd "$ws" || exit 2

rm -rf /tmp/v
python3 -m venv /tmp/v
try_net "pip install (PyPI through the tunnel)" /tmp/v/bin/pip install -q six
/tmp/v/bin/python -c "import six" && ok "python imports the installed package" || bad "python cannot import the installed package"

python3 -m http.server 8123 --bind 127.0.0.1 >/dev/null 2>&1 &
pid=$!
sleep 1
try "local development server on loopback" curl -s --max-time 5 -o /dev/null http://127.0.0.1:8123/npm/package.json
kill "$pid" 2>/dev/null
rm -rf /tmp/v

echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
