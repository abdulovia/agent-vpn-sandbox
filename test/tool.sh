#!/usr/bin/env bash
# A tool inside the sandbox, without an account: the tool starts, and the
# tools a project needs work through the tunnel. Needs the exit profile.
#   test/tool.sh [TOOL]
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"
trap sb_teardown EXIT

tool="${1:-codex}"
export AVS_HOME_VOLUME="avs-home-$tool"
ws="$AVS_ROOT/test/scratch/tool-$tool"
rm -rf "$ws"; mkdir -p "$ws"

sb_tunnel_up
sb_compose run --rm --no-deps -T -w "/host$ws" -v "$AVS_ROOT/test:/kit-test:ro" \
  "$tool" bash /kit-test/tools/smoke.sh "/host$ws" "$(tool_load "$tool"; echo "$TOOL_BIN")" --version
