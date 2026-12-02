#!/usr/bin/env bash
# A tool's own command sandbox inside the sandbox, without an account: what
# test/tools/<tool>.sh checks, over a tunnel of its own — the check `avs verify
# <tool>` runs, for a tool the e2e's verify stage does not cover.
#   test/sandbox.sh TOOL
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

tool="${1:?which tool? 'test/sandbox.sh claude'}"
[ -f "$AVS_ROOT/test/tools/$tool.sh" ] || { echo "test/sandbox.sh: no test/tools/$tool.sh" >&2; exit 2; }
# A home volume of the test's own, made and removed here: not the tool's, which
# may hold a real account.
vol="avs-sandbox-test-$tool"
teardown() { sb_teardown; docker volume rm "$vol" >/dev/null 2>&1 || true; }
trap teardown EXIT
export AVS_HOME_VOLUME="$vol"
ws="$AVS_ROOT/test/scratch/sandbox-$tool"
rm -rf "$ws"; mkdir -p "$ws"

docker image inspect "$(tool_image "$tool")" >/dev/null 2>&1 || sb_compose build "$tool" >/dev/null
sb_tunnel_up
sb_compose run --rm --no-deps -T -w "/host$ws" -v "$AVS_ROOT/test:/kit-test:ro" \
  "$tool" bash "/kit-test/tools/$tool.sh" "/host$ws"
