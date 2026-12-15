#!/usr/bin/env bash
# Builds every image from the files as they are — all of them at once, in one
# build (#60), where compose can say what it builds as BuildKit's bake takes
# it; one after another where it cannot. Needs Docker, jq and the network; a
# few minutes the first time.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
. lib/core.sh; trap - EXIT
. lib/tools.sh
for t in $(tool_ids); do export_tags "$t"; done
export AVS_EXPECT_V4=203.0.113.1 AVS_PROJECT="$ROOT/test/scratch" AVS_PROFILE_FILE=/dev/null AVS_PROFILE_SHA=s AVS_HOME_VOLUME=avs-home-codex
mkdir -p "$AVS_PROJECT"

# What compose builds, as bake takes it: every service of compose.yaml in one
# build, in parallel. A tool's image starts from `avs/base:<tag>`, an image no
# registry has — built in another build, it would be looked up and refused — so
# the base is a context of the same build, `target:base`: the tools wait for
# it. A compose that prints no bake definition (before v2.34) is not asked.
bake="$(mktemp)"; trap 'rm -f "$bake"' EXIT
if COMPOSE_BAKE=true docker compose --project-directory "$ROOT" -f "$ROOT/compose.yaml" build --print 2>/dev/null \
  | jq --arg base "avs/base:$BASE_TAG" '.target |= with_entries(
      if .key == "tunnel" or .key == "base" then .
      else .value.contexts = ((.value.contexts // {}) + {($base): "target:base"}) end)' > "$bake" 2>/dev/null \
  && jq -e '.target.base and .target.tunnel' "$bake" >/dev/null; then
  echo "== every image at once, with bake"
  docker buildx bake --load --file "$bake"
else
  for svc in tunnel base $(tool_ids); do
    echo "== $svc"
    compose build "$svc"
  done
fi
docker images --format '{{.Repository}}:{{.Tag}}  {{.Size}}' | grep '^avs/'
