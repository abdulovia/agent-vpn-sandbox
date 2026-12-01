#!/bin/bash
# Environment and helpers for the test scripts. Source it:
#   source test/lib/env.sh
#
# It copies the exit profile (the Keychain, a file set by AVS_PROFILE_JSON, or
# the profile file) into a private temporary directory, fresh on every run,
# and exports what compose.yaml expects. Nothing secret is printed.
#
#   trap sb_teardown EXIT   # nothing of the sandbox stays running, however the script ends
#   sb_tunnel_up            # a fresh, healthy tunnel for the test
#
# The tests replace the echo services with AVS_ECHO_V4 where there is no
# public exit (test/ci.sh); the probes then use AVS_PROBE_URL, the first of
# them, or api.ipify.org. `test/lib/env.sh --clean` removes the directory.

if [ "${1:-}" = "--clean" ]; then
  dir="${AVS_TEST_DIR:-${TMPDIR%/}/avs-test}"
  if [ -d "$dir" ]; then rm -rf "$dir" && echo "removed $dir"; else echo "nothing to remove"; fi
  return 0 2>/dev/null || exit 0
fi

_self="${BASH_SOURCE[0]:-$0}"
_root="$(cd "$(dirname "$_self")/../.." && pwd)" || return 1 2>/dev/null || exit 1
export AVS_ROOT="$_root"

# The same settings the launcher reads: avs.env next to the launcher, with
# AVS_* keys only; the environment wins over the file.
_avs_load_env_file() {
  local f="$AVS_ROOT/avs.env" line key value
  [ -r "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; value="${line#*=}"
    # printenv instead of ${!key}: this file may be sourced from zsh as well
    case "$key" in AVS_*) printenv "$key" >/dev/null 2>&1 || export "${key}=${value}" ;; esac
  done < "$f"
  return 0
}
_avs_load_env_file

# The launcher's own helpers: the image tags, compose, the tools, the profile
# reader. Its exit trap is dropped: a test sets its own.
ROOT="$AVS_ROOT"
# shellcheck source=../../lib/core.sh
. "$ROOT/lib/core.sh"
# shellcheck source=../../lib/tools.sh
. "$ROOT/lib/tools.sh"
# Where the profile is read from, as the launcher sets it before its modules.
# shellcheck disable=SC2034
PROFILE_SERVICE="${AVS_PROFILE_SERVICE:-agent-vpn-sandbox}"
# shellcheck disable=SC2034
PROFILE_ACCOUNT="${AVS_PROFILE_ACCOUNT:-exit-profile}"
# shellcheck disable=SC2034
PROFILE_JSON="${AVS_PROFILE_JSON:-}"
# shellcheck source=../../lib/secrets.sh
. "$ROOT/lib/secrets.sh"
trap - EXIT

dir="${AVS_TEST_DIR:-${TMPDIR%/}/avs-test}"

# A private copy of the profile, fresh on every run: a copy from an earlier
# run could be the profile of another exit.
(umask 077 && mkdir -p "$dir" && chmod 700 "$dir" && profile_read > "$dir/tunnel_profile.new") \
  || { rm -f "$dir/tunnel_profile.new"; echo "cannot read the exit profile: see 'avs profile set' and avs.env.example" >&2; return 1 2>/dev/null || exit 1; }
mv -f "$dir/tunnel_profile.new" "$dir/tunnel_profile"
# The file itself may be world-readable: only the private directory protects
# it on the host, and inside the tunnel container sing-box runs as its own
# user and must be able to read it.
chmod 644 "$dir/tunnel_profile"

export AVS_PROFILE_FILE="$dir/tunnel_profile"
_sha="$(sha256 "$AVS_PROFILE_FILE")" || _sha=""
_v4="$(jq -r .exit.ipv4 "$AVS_PROFILE_FILE")" || _v4=""
_v6="$(jq -r '.exit.ipv6 // ""' "$AVS_PROFILE_FILE")" || _v6=""
export AVS_PROFILE_SHA="$_sha" AVS_EXPECT_V4="$_v4" AVS_EXPECT_V6="$_v6"
if [ "$(jq -r 'if has("endpoint") then "endpoint" else "outbound" end' "$AVS_PROFILE_FILE")" = endpoint ]; then
  _h="$(jq -r '.endpoint.peers[0].address' "$AVS_PROFILE_FILE")" || _h=""
  _p="$(jq -r '.endpoint.peers[0].port' "$AVS_PROFILE_FILE")" || _p=""
  export AVS_EXIT_HOST="$_h" AVS_EXIT_PORT="$_p"
else
  _h="$(jq -r .outbound.server "$AVS_PROFILE_FILE")" || _h=""
  _p="$(jq -r '.outbound.server_port // 443' "$AVS_PROFILE_FILE")" || _p=443
  export AVS_EXIT_HOST="$_h" AVS_EXIT_PORT="$_p"
fi
# What compose mounts at /home/dev: the tool's own home volume. Most tests run
# codex; test/tool.sh names the one it is given.
export AVS_HOME_VOLUME="avs-home-codex"
# One URL that answers the exit address, for the probes of the tests.
export AVS_PROBE_URL="${AVS_ECHO_V4:-}"
AVS_PROBE_URL="${AVS_PROBE_URL%% *}"
[ -n "$AVS_PROBE_URL" ] || export AVS_PROBE_URL=https://api.ipify.org
export AVS_PROJECT="${AVS_PROJECT:-$AVS_ROOT/test/scratch}"
mkdir -p "$AVS_PROJECT"
# compose.yaml names the image of every tool; all of them must resolve.
for _t in $(tool_ids); do export_tags "$_t"; done

sb_compose() { docker compose --project-directory "$AVS_ROOT" -f "$AVS_ROOT/compose.yaml" "$@"; }
sb_oneoffs() { docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.oneoff=True"; }
_SB_ONEOFFS_BEFORE="$(sb_oneoffs | tr '\n' ' ')"

# A stopped tunnel keeps a stale health status; start from a fresh container.
sb_tunnel_up() {
  sb_compose rm -sf tunnel >/dev/null 2>&1 || true
  sb_compose up -d --wait --wait-timeout 150 tunnel >/dev/null || { sb_compose logs --tail 5 tunnel; return 1; }
}

# The rule: after a test, nothing of the sandbox keeps running. Removes the
# one-off containers this script created (not sessions that were already
# running) and stops the tunnel once no session is left.
sb_teardown() {
  local id
  for id in $(sb_oneoffs); do
    case " $_SB_ONEOFFS_BEFORE " in *" $id "*) ;; *) docker rm -f "$id" >/dev/null 2>&1 ;; esac
  done
  [ -z "$(sb_oneoffs)" ] && sb_compose stop tunnel >/dev/null 2>&1
  return 0
}
