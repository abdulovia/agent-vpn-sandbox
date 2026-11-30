#!/usr/bin/env bash
# The storm inside a tool container, through the real entrypoint (so the
# egress gate runs first). Needs the exit profile; no account.
#   test/storm.sh [TOOL] [--canary HOST:PORT]
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"
trap sb_teardown EXIT

tool="${1:-codex}"; [ "$#" -eq 0 ] || shift
sb_tunnel_up
sb_compose run --rm --no-deps -T -v "$AVS_ROOT/test:/kit-test:ro" \
  "$tool" python3 /kit-test/storm.py "$@"
