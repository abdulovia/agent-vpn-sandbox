#!/bin/sh
# Egress check of the environment, shared by the tunnel's healthcheck and by
# the gate of every tool image (all images copy this one file).
#
# Asks echo services which address they see. Two must name the exit address,
# and none may name another one; an address other than the exit's is the worst
# outcome and fails the check at once. Observed addresses are never printed:
# on failure the wrong address could be the host's real one.
#
#   AVS_EXPECT_V4       the exit address, IPv4 (required)
#   AVS_EXPECT_V6       the exit address, IPv6 (optional; checked when set)
#   AVS_ECHO_V4/_V6     space-separated echo URLs (for tests)
#   AVS_ECHO_NEED       agreeing answers required (default 2)
# Exit code: 0 verified, 1 not verified.
set -u

want4="${AVS_EXPECT_V4:-}"
want6="${AVS_EXPECT_V6:-}"
services4="${AVS_ECHO_V4:-https://api.ipify.org https://www.cloudflare.com/cdn-cgi/trace https://icanhazip.com https://checkip.amazonaws.com}"
# api.ipify.org answers on IPv4 only; the 64 variant answers on both families.
services6="${AVS_ECHO_V6:-https://api64.ipify.org https://www.cloudflare.com/cdn-cgi/trace https://icanhazip.com}"
need="${AVS_ECHO_NEED:-2}"
# Six seconds per request: four dead services take 24 s, inside the 30 s that
# Docker gives the healthcheck.
timeout="${AVS_ECHO_TIMEOUT:-6}"

ask() { # FAMILY URL — the address the service saw, or nothing
  body="$(curl "-$1" -s --max-time "$timeout" "$2" 2>/dev/null)" || return 0
  case "$2" in
    */trace) printf '%s\n' "$body" | sed -n 's/^ip=//p' | head -n 1 ;;   # one key=value per line
    *)       printf '%s\n' "$body" | tr -d ' \r' | head -n 1 ;;           # the bare address
  esac
}

check() { # FAMILY WANT SERVICES LABEL
  match=0; other=0; answered=0
  if [ -z "$2" ]; then echo "egress: the $4 address of the exit is not set"; return 1; fi
  for url in $3; do
    got="$(ask "$1" "$url")"
    [ -n "$got" ] || continue
    answered=$((answered + 1))
    if [ "$got" = "$2" ]; then match=$((match + 1)); else other=$((other + 1)); fi
    # Enough witnesses agree: a third one is not needed.
    if [ "$match" -ge "$need" ] && [ "$other" -eq 0 ]; then return 0; fi
  done
  if [ "$other" -gt 0 ]; then
    echo "egress: $4: an echo service saw an address that is not the exit's"
  elif [ "$answered" -eq 0 ]; then
    echo "egress: $4: no echo service answered"
  else
    echo "egress: $4: only $match of $need echo services saw the exit address"
  fi
  return 1
}

[ -n "$want4" ] || { echo "egress: AVS_EXPECT_V4 is not set"; exit 1; }
check 4 "$want4" "$services4" IPv4 || exit 1
[ -z "$want6" ] || check 6 "$want6" "$services6" IPv6 || exit 1
echo "egress: ok"
exit 0
