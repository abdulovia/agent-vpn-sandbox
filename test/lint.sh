#!/usr/bin/env bash
# What runs on every push: shellcheck over every shell script, the public
# audit, the executable bits, and that compose accepts the files as they are.
# Needs Docker; where shellcheck is not installed, the pinned image is used.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
rc=0

sh_scripts=(tunnel/entrypoint.sh shared/egress-check.sh)

if command -v shellcheck >/dev/null 2>&1; then
  sc() { shellcheck "$@"; }
else
  image=koalaman/shellcheck:stable@sha256:bb596a0d169b85ddd81d8b6d3a2ff6d5baf5fca10b97f575ebc647c3dff62b3d
  sc() { docker run --rm -e LANG=C.UTF-8 -e LC_ALL=C.UTF-8 -v "$ROOT:/mnt:ro" -w /mnt "$image" "$@"; }
fi

echo "== shellcheck"
sc -x -S style agent-vpn-sandbox install.sh lib/*.sh test/*.sh test/lib/*.sh test/tools/*.sh seccomp/build.sh || rc=1
sc -s sh -S style "${sh_scripts[@]}" || rc=1

echo "== the executable bits"
for f in agent-vpn-sandbox install.sh test/*.sh test/lib/*.sh test/tools/*.sh seccomp/build.sh; do
  [ -x "$f" ] || { echo "  not executable: $f"; rc=1; }
done

echo "== the public audit"
./test/audit-public.sh || rc=1

echo "== compose"
(
  ROOT="$PWD"
  # shellcheck source=lib/core.sh
  . lib/core.sh; trap - EXIT
  # shellcheck source=lib/tools.sh
  . lib/tools.sh
  for t in $(tool_ids); do export_tags "$t"; done
  export AVS_EXPECT_V4=203.0.113.1 AVS_PROJECT="$ROOT/test/scratch" AVS_PROFILE_FILE=/dev/null AVS_PROFILE_SHA=s
  docker compose config --quiet
) || rc=1

echo "LINT: $([ "$rc" -eq 0 ] && echo passed || echo failed)"
exit "$rc"
