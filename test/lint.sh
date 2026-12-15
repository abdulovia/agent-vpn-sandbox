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
  # Pinned by its digest: the image of 0.12.0, which knows SC2337 — a `grep -q`
  # at the end of a pipe under pipefail (#59). A tag alone would move.
  image=koalaman/shellcheck:v0.12.0@sha256:58f379f5dc85dd049c9795f66706745f7cf9c8638f5149f4a5b87c0d42de4149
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
if grep -q 'kit_' <<<"$helpers"; then echo "  a helper of the old names is still called: $helpers"; rc=1; fi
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

echo "== a grep that alternates says -E, or takes one pattern per -e"
# `\|` in a basic regular expression is a GNU extension: BSD grep — the grep of
# macOS — reads the alternatives as one pattern with bars in it, and the lines
# it was meant to drop go through. `avs upgrade` listed the tunnel image it had
# just rebuilt for removal on a Mac (#50); no test runs `upgrade`, and no Linux
# host could see it.
while IFS= read -r hit; do echo "  $hit"; rc=1; done \
  < <(grep -n '\\|' agent-vpn-sandbox lib/*.sh install.sh | grep grep | grep -v -e 'grep -[A-Za-z]*[EF]' -e egrep -e fgrep)

echo "== the Go source holds no shell"
# The launcher in Go is a program, not the shell one in another syntax: an
# `sh -c` in it is a program no compiler and no test sees, and a bash the
# binary needs on the host — which is what the move to Go is to do away with
# (docs/decisions/0001-the-launcher-in-go.md). The one thing allowed is a
# definition's own command, sent to the shell of the tool's image, and the line
# that does it says why. The tests run the shell launcher as the reference.
while IFS= read -r hit; do echo "  $hit"; rc=1; done \
  < <(grep -rnE '"(sh|bash|dash|zsh)"|"-c"' --include='*.go' --exclude='*_test.go' cmd internal | grep -v 'avs:allow-shell')

echo "== every file an image's Dockerfile copies is in the fingerprint of its tag"
# The tag of an image is the fingerprint of a list (lib/core.sh): a file its
# Dockerfile copies and the list leaves out keeps the old image running after a
# change to that file alone. A tool's tag is every file of its directory, as in
# tool_tag, so its Dockerfile copies from there and nowhere else.
(
  ROOT="$PWD"; bad=0
  # shellcheck source=lib/core.sh
  . lib/core.sh; trap - EXIT
  # shellcheck source=lib/tools.sh
  . lib/tools.sh
  # The sources of the COPY lines: every word but the last, the destination; a
  # COPY --from takes nothing from the checkout.
  copies() { awk 'toupper($1) == "COPY" && !/--from=/ { for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i }' "$1"; }
  tag_covers() { # IMAGE DOCKERFILE FILE... — the files the tag is made of
    local image="$1" dockerfile="$2" f src; shift 2
    for f in "$@"; do
      [ -f "$f" ] || { echo "  $image: ${f#"$ROOT/"} is in the list of its tag, and is not there"; bad=1; }
    done
    for src in $(copies "$dockerfile"); do
      for f in "$@"; do [ "$f" = "$ROOT/$src" ] && continue 2; done
      echo "  $image: $src is copied into the image and is not in the list of its tag"; bad=1
    done
  }
  tag_covers tunnel tunnel/Dockerfile "${TUNNEL_FILES[@]}"
  tag_covers base base/Dockerfile "${BASE_FILES[@]}"
  for t in $(tool_ids); do
    [ -f "$ROOT/tools/$t/Dockerfile" ] || continue
    for src in $(copies "tools/$t/Dockerfile"); do
      case "$src" in "tools/$t"/*) ;; *) echo "  $t: $src is copied into the image from outside the tool's directory, and its tag is made of that directory alone"; bad=1 ;; esac
    done
  done
  exit "$bad"
) || rc=1

echo "== a tool's tag does not depend on where the checkout is"
# The tag is the fingerprint of the tool's files under their paths from the
# checkout. It was under their absolute paths (#52): a second clone, or one that
# moved, built every tool image again. The same checkout through another path
# to it must give the same tag.
(
  ROOT="$PWD"; link="$(mktemp -d)/root"
  trap 'rm -rf "${link%/*}"' EXIT
  ln -s "$ROOT" "$link"
  tag_from() { ROOT="$1" bash -c '. lib/core.sh; trap - EXIT; . lib/tools.sh; tool_tag "$2"' avs "$1" "$2"; }
  for t in tools/*/tool.sh; do
    t="${t#tools/}"; t="${t%/tool.sh}"
    a="$(tag_from "$ROOT" "$t")"; b="$(tag_from "$link" "$t")"
    [ "$a" = "$b" ] || { echo "  the tag of $t changes with the path to the checkout: $a, $b"; exit 1; }
  done
) || rc=1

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
