#!/usr/bin/env bash
# Every example profile must pass the tunnel's --check: the structure the
# tunnel accepts, and a config sing-box accepts. The bad shapes must fail.
# Needs Docker; no exit server, no account.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/lib/core.sh"
trap - EXIT
docker_ok

pass=0; fail=0
ok()  { echo "  ok    $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $*"; fail=$((fail + 1)); }

docker build -q -t "avs/tunnel:$TUNNEL_TAG" -f "$ROOT/tunnel/Dockerfile" "$ROOT" >/dev/null
check() { docker run --rm -i --entrypoint /usr/local/bin/entrypoint.sh "avs/tunnel:$TUNNEL_TAG" --check; }

echo "== the examples"
for f in "$ROOT"/examples/profiles/*.json; do
  if out="$(check < "$f" 2>&1)"; then ok "$(basename "$f"): $out"; else bad "$(basename "$f"): $out"; fi
done

echo "== what must be refused"
must_fail() { # LABEL JSON
  local out rc=0
  out="$(printf '%s' "$2" | check 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then ok "$1: $out"; else bad "$1: accepted"; fi
}
must_fail "not JSON" '{'
must_fail "neither an outbound nor an endpoint" '{"exit":{"ipv4":"192.0.2.10"}}'
must_fail "both an outbound and an endpoint" '{"exit":{"ipv4":"192.0.2.10"},"outbound":{"type":"trojan","server":"192.0.2.10","server_port":443,"password":"x"},"endpoint":{"type":"wireguard"}}'
must_fail "direct as the exit" '{"exit":{"ipv4":"192.0.2.10"},"outbound":{"type":"direct"}}'
must_fail "no server" '{"exit":{"ipv4":"192.0.2.10"},"outbound":{"type":"trojan","server_port":443,"password":"x"}}'
must_fail "a peer without a port" '{"exit":{"ipv4":"192.0.2.10"},"endpoint":{"type":"wireguard","address":["10.8.0.2/32"],"private_key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","peers":[{"address":"192.0.2.10","public_key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","allowed_ips":["0.0.0.0/0"]}]}}'
must_fail "a resolver without a server" '{"exit":{"ipv4":"192.0.2.10"},"outbound":{"type":"trojan","server":"192.0.2.10","server_port":443,"password":"x"},"dns":{"name":"dns.example.net"}}'
must_fail "a block list that is not a list of URLs" '{"exit":{"ipv4":"192.0.2.10"},"outbound":{"type":"trojan","server":"192.0.2.10","server_port":443,"password":"x"},"dns":{"server":"9.9.9.9","block":["ads"]}}'

echo "== the resolver's name is pinned"
# `avs profile set` resolves the resolver's name once, as the server's, and
# keeps it as the name for TLS. The lookup is replaced here: nothing is asked
# of the network. The launcher's module, with the settings its entry point makes.
out="$( (
  # shellcheck disable=SC2034
  PROFILE_SERVICE="${AVS_PROFILE_SERVICE:-agent-vpn-sandbox}" PROFILE_ACCOUNT="${AVS_PROFILE_ACCOUNT:-exit-profile}" PROFILE_JSON=""
  # shellcheck source=../lib/secrets.sh
  . "$ROOT/lib/secrets.sh"
  # shellcheck disable=SC2329
  resolve_v4() { echo "192.0.2.53"; }
  f="$(mktemp "${TMPDIR%/}/avs.XXXXXX")"
  printf '%s' '{"exit":{"ipv4":"192.0.2.10"},"outbound":{"type":"trojan","server":"192.0.2.10","server_port":443,"password":"x"},"dns":{"server":"dns.example.net"}}' > "$f"
  profile_pin "$f" | jq -r '.dns.server + " " + .dns.name'
  rm -f "$f" ) 2>&1 )"
if [ "$out" = "192.0.2.53 dns.example.net" ]; then ok "a name is resolved once, and kept as the name for TLS"
else bad "the resolver's name is not pinned: $out"; fi

echo "RESULT pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
