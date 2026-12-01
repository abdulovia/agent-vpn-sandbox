#!/usr/bin/env bash
# Builds every image from the files as they are, one after another. Needs
# Docker and the network; a few minutes the first time.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
. lib/core.sh; trap - EXIT
. lib/tools.sh
for t in $(tool_ids); do export_tags "$t"; done
export AVS_EXPECT_V4=203.0.113.1 AVS_PROJECT="$ROOT/test/scratch" AVS_PROFILE_FILE=/dev/null AVS_PROFILE_SHA=s AVS_HOME_VOLUME=avs-home-codex
mkdir -p "$AVS_PROJECT"
for svc in tunnel base $(tool_ids); do
  echo "== $svc"
  compose build "$svc"
done
docker images --format '{{.Repository}}:{{.Tag}}  {{.Size}}' | grep '^avs/'
