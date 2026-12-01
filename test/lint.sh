#!/usr/bin/env bash
# What runs on every push: shellcheck over every shell script, the public
# audit, the executable bits, that compose accepts the files as they are, and
# actionlint over the workflows. Needs Docker; where shellcheck is not
# installed, the pinned image is used.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
rc=0

sh_scripts=(tunnel/entrypoint.sh tunnel/avs-iptables shared/egress-check.sh test/ci/wg-peer.sh)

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

echo "== the helpers the tests call are the ones lib/env.sh defines"
# A helper renamed and a caller missed once: the test then fails at runtime only.
helpers="$(grep -hoE '\b(sb|kit)_[a-z_]+' test/*.sh test/lib/*.sh | sort -u | tr '\n' ' ')"
if printf '%s' "$helpers" | grep -q 'kit_'; then echo "  a helper of the old names is still called: $helpers"; rc=1; fi
for h in $helpers; do
  grep -qE "^(function )?$h\(\)" test/lib/env.sh || { echo "  $h is called but not defined in test/lib/env.sh"; rc=1; }
done

echo "== arrays that can be empty are expanded through the guard"
# `arr=()` somewhere and a plain "${arr[@]}" elsewhere: bash 3.2 — the shell of
# macOS — stops there with "unbound variable" under set -u, and newer shells
# say nothing. It went through every test once: the tests run the launcher
# without a terminal, and it is the terminal that empties the array.
names="$(grep -hoE '[A-Za-z_][A-Za-z_0-9]*=\(\)' agent-vpn-sandbox lib/*.sh | sed -E 's/=\(\)$//' | sort -u)"
for n in $names; do
  if grep -nE '(^|[^+])"\$\{'"$n"'\[@\]\}"' agent-vpn-sandbox lib/*.sh; then
    echo "  $n is emptied somewhere: write \${${n}[@]+\"\${${n}[@]}\"}"; rc=1
  fi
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
  export AVS_EXPECT_V4=203.0.113.1 AVS_PROJECT="$ROOT/test/scratch" AVS_PROFILE_FILE=/dev/null AVS_PROFILE_SHA=s AVS_HOME_VOLUME=avs-home-codex
  docker compose config --quiet
) || rc=1

echo "== actionlint"
# Here, and not only in a step of the workflow: a workflow that does not parse
# keeps every job of the run from starting, the lint job's own step included.
docker run --rm -v "$PWD:/repo" --entrypoint sh rhysd/actionlint:latest@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667 -c 'actionlint -color /repo/.github/workflows/*.yml' || rc=1

echo "LINT: $([ "$rc" -eq 0 ] && echo passed || echo failed)"
exit "$rc"
