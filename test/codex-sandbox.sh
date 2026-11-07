#!/usr/bin/env bash
# Codex CLI's own command sandbox inside its tool container. The checks run
# through the real entrypoint, so the egress gate is exercised on the way.
# Nothing here needs an account.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"
trap kit_teardown EXIT

ws="$AVS_ROOT/test/scratch"
mkdir -p "$ws"
kit_tunnel_up
kit_compose run --rm --no-deps -T -w "/host$ws" \
  -v "$AVS_ROOT/test:/kit-test:ro" \
  codex bash /kit-test/tools/codex.sh "/host$ws"
