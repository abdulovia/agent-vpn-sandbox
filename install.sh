#!/bin/bash
# Installs the launcher: two small shims in a bin directory, the full name
# and the short one, both pointing at this checkout. A `git pull` here is an
# update; nothing is copied.
#
#   ./install.sh                  into /usr/local/bin (writable with sudo)
#   PREFIX="$HOME/.local" ./install.sh
#                                  into a directory of your own (on your PATH)
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${PREFIX:-/usr/local}"
[ -f "$ROOT/agent-vpn-sandbox" ] || { echo "install: run it from the checkout" >&2; exit 1; }

if ! mkdir -p "$PREFIX/bin" 2>/dev/null || [ ! -w "$PREFIX/bin" ]; then
  echo "install: $PREFIX/bin is not writable. Run it with sudo, or choose a prefix of your own: PREFIX=\"\$HOME/.local\" ./install.sh" >&2
  exit 1
fi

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
