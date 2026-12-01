# shellcheck shell=bash
# verify.sh — what the sandbox proves about itself.

cmd_verify() { # [TOOL]
  local tool="${1:-}" rc=0 ws
  [ -n "$tool" ] || tool="$(default_tool)"
  tool_load "$tool"
  docker_ok
  ensure_images "$tool"
  load_profile
  # With the host itself leaving through the exit, the exit check cannot tell
  # the sandbox's tunnel from the host's own full tunnel: the report would be
  # green and mean nothing.
  if host_leaves_through_exit && [ "${AVS_ALLOW_VPN:-0}" != 1 ]; then
    die "verify: the host itself leaves through the exit address (a VPN to the same server is on), so the exit check proves nothing. Turn the VPN off, or set AVS_ALLOW_VPN=1."
  fi
  reap_stale
  tunnel_up
  echo "== the firewall in the tunnel's namespace"
  if fw_rule_ok; then echo "  ok    only sing-box sends from eth0"; else echo "  FAIL  the rule is missing"; rc=1; fi
  if [ -f "$ROOT/test/tools/$tool.sh" ]; then
    echo "== $TOOL_NAME's own command sandbox"
    ws="$ROOT/test/scratch"; mkdir -p "$ws"
    AVS_PROJECT="$ws" compose run --rm --no-deps -T -w "/host$ws" -v "$ROOT/test:/kit-test:ro" \
      "$tool" bash "/kit-test/tools/$tool.sh" "/host$ws" || rc=1
  fi
  echo "== attempts to leave the sandbox"
  ws="$ROOT/test/scratch"; mkdir -p "$ws"
  AVS_PROJECT="$ws" compose run --rm --no-deps -T -e AVS_STORM_ECHO="${AVS_STORM_ECHO:-}" -e AVS_STORM_LEAK_PROBE="${AVS_STORM_LEAK_PROBE:-}" -v "$ROOT/test:/kit-test:ro" \
    "$tool" python3 /kit-test/storm.py || rc=1
  if [ "$rc" -eq 0 ]; then echo "VERIFY: passed"; else echo "VERIFY: failed"; fi
  after_session
  exit "$rc"
}
