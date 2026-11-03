#!/bin/bash
# Entry point of every tool image: a passwd entry for a uid the image does not
# know, the tool's own first-run preparation (/etc/avs/entrypoint.d), the
# egress gate, and only then the command. This is the second gate; the first
# is the launcher's own check on the host. Even `docker compose run <tool>`
# by hand does not start the tool unless the outside world sees the exit
# address.
set -eu

if ! getent passwd "$(id -u)" >/dev/null 2>&1; then
  umask 077
  printf 'dev:x:%s:%s:dev:%s:/bin/bash\n' "$(id -u)" "$(id -g)" "$HOME" > "$HOME/.nss-passwd"
  printf 'dev:x:%s:\n' "$(id -g)" > "$HOME/.nss-group"
  export LD_PRELOAD="libnss_wrapper.so${LD_PRELOAD:+ $LD_PRELOAD}"
  export NSS_WRAPPER_PASSWD="$HOME/.nss-passwd" NSS_WRAPPER_GROUP="$HOME/.nss-group"
fi

# What a tool image prepares before the first run: a default configuration, a
# directory. Nothing here may start the tool or touch the network.
for f in /etc/avs/entrypoint.d/*.sh; do
  if [ -e "$f" ]; then . "$f"; fi
done

# The project's own checks run in containers of these images without the gate.
if [ -n "${AVS_SKIP_GATE:-}" ]; then
  exec "$@"
fi

/usr/local/lib/avs/egress-check.sh || exit 71   # 71: exit not verified
exec "$@"
