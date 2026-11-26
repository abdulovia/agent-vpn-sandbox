#!/bin/bash
# SSH to the exit server for the canary test. Source it after lib/env.sh:
#   source test/lib/exit.sh
#   exit_ssh bash -s <<'EOF' ... EOF
#
# Only with a temporary key (AVS_EXIT_KEY), only after the host key is
# checked against a fingerprint you supply (AVS_EXIT_FINGERPRINT); both
# come from agent-vpn-sandbox.env or the environment. One multiplexed connection:
# a fail2ban on the exit server bans repeated SSH logins.

EXIT_SSH_DIR=/tmp/cs-ssh

exit_ssh() {
  local key="${AVS_EXIT_KEY:-}" fp="${AVS_EXIT_FINGERPRINT:-}" got
  [ -n "$key" ] && [ -r "$key" ] || { echo "exit_ssh: set AVS_EXIT_KEY to a readable temporary key" >&2; return 1; }
  [ -n "$fp" ] || { echo "exit_ssh: set AVS_EXIT_FINGERPRINT to the fingerprint of the exit server host key" >&2; return 1; }
  umask 077
  mkdir -p "$EXIT_SSH_DIR"
  if [ ! -s "$EXIT_SSH_DIR/known_hosts" ]; then
    ssh-keyscan -T 10 -t ed25519 "$AVS_EXPECT_V4" 2>/dev/null > "$EXIT_SSH_DIR/scan"
    got="$(ssh-keygen -lf "$EXIT_SSH_DIR/scan" 2>/dev/null | awk '{print $2}')"
    [ "$got" = "$fp" ] || { rm -f "$EXIT_SSH_DIR/scan"; echo "exit_ssh: the host key of the exit server does not match AVS_EXIT_FINGERPRINT" >&2; return 1; }
    mv "$EXIT_SSH_DIR/scan" "$EXIT_SSH_DIR/known_hosts"
  fi
  ssh -i "$key" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15 \
      -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$EXIT_SSH_DIR/known_hosts" \
      -o ControlMaster=auto -o ControlPath="$EXIT_SSH_DIR/cm-%C" -o ControlPersist=1800 \
      -o ServerAliveInterval=30 "root@$AVS_EXPECT_V4" "$@"
}

exit_ssh_close() { ssh -o ControlPath="$EXIT_SSH_DIR/cm-%C" -O exit "root@$AVS_EXPECT_V4" 2>/dev/null || true; }
