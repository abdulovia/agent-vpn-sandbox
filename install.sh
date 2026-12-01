#!/bin/bash
# Installs the launcher: two small shims in a bin directory, the full name
# and the short one, both pointing at this checkout. A `git pull` here is an
# update; nothing is copied.
#
#   ./install.sh                  into /usr/local/bin (writable with sudo)
#   PREFIX="$HOME/.local" ./install.sh
#                                  into a directory of your own (on your PATH)
set -eu

# Links resolved: run through a link, ROOT is the checkout, not the link's directory.
# Forty links, like the kernel: a link that points back at itself ends here.
self="$0"
for _ in $(seq 1 40); do
  [ -L "$self" ] || break
  link="$(readlink "$self")"
  case "$link" in /*) self="$link" ;; *) self="$(dirname "$self")/$link" ;; esac
done
ROOT="$(cd "$(dirname "$self")" 2>/dev/null && pwd)" || true
PREFIX="${PREFIX:-/usr/local}"
[ -f "$ROOT/agent-vpn-sandbox" ] && [ -r "$ROOT/lib/core.sh" ] || { echo "install: run it from the checkout" >&2; exit 1; }

if ! mkdir -p "$PREFIX/bin" 2>/dev/null || [ ! -w "$PREFIX/bin" ]; then
  echo "install: $PREFIX/bin is not writable. Run it with sudo, or choose a prefix of your own: PREFIX=\"\$HOME/.local\" ./install.sh" >&2
  exit 1
fi

# A link to the launcher is what people make by hand. Writing a shim through it
# would replace the launcher itself with two lines, so the link is refused.
for name in agent-vpn-sandbox avs; do
  [ -L "$PREFIX/bin/$name" ] || continue
  echo "install: $PREFIX/bin/$name is a link. Remove it and run this again:" >&2
  echo "  rm $PREFIX/bin/$name" >&2
  exit 1
done

for name in agent-vpn-sandbox avs; do
  printf '#!/bin/sh\nexec "%s/agent-vpn-sandbox" "$@"\n' "$ROOT" > "$PREFIX/bin/$name"
  chmod 0755 "$PREFIX/bin/$name"
  echo "installed $PREFIX/bin/$name"
done

echo
echo "Next:"
echo "  avs doctor            what is missing on this computer (Docker, jq)"
echo "  avs profile set       the exit profile, as JSON on stdin (see examples/profiles/)"
echo "  avs setup             build the images and verify the sandbox"
case ":$PATH:" in
  *":$PREFIX/bin:"*) ;;
  *) echo; echo "$PREFIX/bin is not on your PATH." ;;
esac
