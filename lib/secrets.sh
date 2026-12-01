# shellcheck shell=bash
# secrets.sh — carrying secrets to another computer, and the exit profile.
# stdin and stdout carry the data (so the commands can sit in a pipeline with
# pbcopy/pbpaste); the passphrase always comes from the terminal; files that
# hold a secret live only in the private temporary directory.

# Where the exit profile is kept: a generic password in the login Keychain on
# a Mac, a file of mode 600 anywhere else (Linux, WSL).
PROFILE_STORE=keychain
PROFILE_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/avs/profile"
if ! [ -x /usr/bin/security ] || [ "$(uname -s)" != Darwin ]; then PROFILE_STORE="file"; fi
if [ -n "$PROFILE_JSON" ]; then PROFILE_STORE="env"; fi

CIPHER_ARGS=(-aes-256-cbc -pbkdf2 -salt -a)
OPENSSL="$(command -v openssl 2>/dev/null || echo /usr/bin/openssl)"

passphrase() { # VARNAME PROMPT
  local tty_=/dev/tty
  { : < "$tty_" && : > "$tty_"; } 2>/dev/null || die "a terminal is needed to type the passphrase."
  stty -echo < "$tty_" 2>/dev/null || true
  printf '%s: ' "$2" > "$tty_"
  IFS= read -r "$1" < "$tty_" || true
  stty echo < "$tty_" 2>/dev/null || true
  echo > "$tty_"
}

clipboard_clear() {
  if command -v pbcopy >/dev/null 2>&1; then pbcopy < /dev/null 2>/dev/null || true
  elif command -v xclip >/dev/null 2>&1; then xclip -selection clipboard -i < /dev/null 2>/dev/null || true
  fi
  return 0
}

secret_export() { # stdin: the secret; stdout: the encrypted blob
  local p1 p2
  private_dir >/dev/null
  passphrase p1 "Passphrase to carry it over"
  passphrase p2 "Once more"
  if [ -z "$p1" ] || [ "$p1" != "$p2" ]; then die "the passphrases are empty or differ."; fi
  cat > "$TMPDIR_KIT/plain"
  printf '%s' "$p1" > "$TMPDIR_KIT/pass"
  "$OPENSSL" enc "${CIPHER_ARGS[@]}" -in "$TMPDIR_KIT/plain" -pass file:"$TMPDIR_KIT/pass"
  rm -f "$TMPDIR_KIT/plain" "$TMPDIR_KIT/pass"
}

secret_import() { # stdin: the encrypted blob; stdout: the secret
  local p rc=0
  private_dir >/dev/null
  cat > "$TMPDIR_KIT/enc"
  passphrase p "Passphrase to carry it over"
  printf '%s' "$p" > "$TMPDIR_KIT/pass"
  "$OPENSSL" enc "${CIPHER_ARGS[@]}" -d -in "$TMPDIR_KIT/enc" -pass file:"$TMPDIR_KIT/pass" || rc=$?
  rm -f "$TMPDIR_KIT/enc" "$TMPDIR_KIT/pass"
  if [ "$rc" -ne 0 ]; then die "cannot decrypt: a wrong passphrase, or damaged data."; fi
}

# ---- the exit profile -------------------------------------------------------

profile_read() { # prints the profile: the JSON file, the Keychain item, or the profile file
  case "$PROFILE_STORE" in
    env)      cat "$PROFILE_JSON" ;;
    keychain) /usr/bin/security find-generic-password -s "$PROFILE_SERVICE" -a "$PROFILE_ACCOUNT" -w 2>/dev/null ;;
    file)     cat "$PROFILE_FILE" ;;
  esac
}

# Prints where the profile is kept, for messages.
profile_where() {
  case "$PROFILE_STORE" in
    env)      echo "$PROFILE_JSON" ;;
    keychain) echo "the Keychain ($PROFILE_SERVICE / $PROFILE_ACCOUNT)" ;;
    file)     echo "$PROFILE_FILE" ;;
  esac
}

# A profile is {"exit": {"ipv4": …, "ipv6": …}} plus one of two things:
# "outbound", a sing-box outbound to one server, or "endpoint", a WireGuard
# interface with one peer that is the exit. Prints what is wrong with one, or
# nothing.
profile_validate() { # FILE
  local f="$1" v kind list
  jq -e . "$f" >/dev/null 2>&1 || { echo "it is not JSON"; return 1; }
  v="$(jq -r '.exit.ipv4 // empty' "$f")"
  printf '%s' "$v" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || { echo "exit.ipv4 is missing, or not an IPv4 address: it is the address the outside world must see"; return 1; }
  kind="$(jq -r 'if has("outbound") and has("endpoint") then "both" elif has("outbound") then "outbound" elif has("endpoint") then "endpoint" else "none" end' "$f")"
  case "$kind" in
    both) echo "the profile has both an outbound and an endpoint: one of them is the exit"; return 1 ;;
    none) echo "the profile has neither an outbound nor an endpoint"; return 1 ;;
  esac
  list="$ROOT/shared/outbound-types"
  [ "$kind" = endpoint ] && list="$ROOT/shared/endpoint-types"
  v="$(jq -r ".$kind.type // empty" "$f")"
  grep -qx -- "$v" "$list" || { echo "the $kind type is missing, or not one of the single-server kinds ($(basename "$list"))"; return 1; }
  if [ "$kind" = outbound ]; then
    jq -e '.outbound | (.server | type == "string" and length > 0) and (.server_port | type == "number" and . > 0 and . < 65536)' "$f" >/dev/null 2>&1 \
      || { echo "the outbound needs a server and a server_port"; return 1; }
  else
    jq -e '.endpoint | (.address | type == "array" and length > 0) and (.peers | type == "array" and length > 0) and (.peers[0].address | type == "string" and length > 0) and (.peers[0].port | type == "number" and . > 0 and . < 65536)' "$f" >/dev/null 2>&1 \
      || { echo "the endpoint needs an address, and a first peer with an address and a port"; return 1; }
  fi
  # The resolver the profile chooses: validated as the tunnel validates it.
  if [ "$(jq -r 'has("dns")' "$f")" = true ]; then
    jq -e '.dns | type == "object" and (.server | type == "string" and length > 0)
      and ((.name // "") | type == "string")
      and ((.port // 443) | type == "number" and . > 0 and . < 65536)
      and ((.path // "/") | type == "string" and startswith("/"))
      and ((.block // []) | type == "array" and all(.[]; type == "string" and test("^https?://")))' "$f" >/dev/null 2>&1 \
      || { echo "the dns of the profile needs a server; a name that is a string, a port, a path that starts with a slash, and block, a list of URLs"; return 1; }
  fi
  return 0
}

# The first IPv4 address of a name, resolved on this computer.
resolve_v4() { # HOST
  local h="$1" a
  if printf '%s' "$h" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then echo "$h"; return 0; fi
  a="$(dig +short +time=3 +tries=1 A "$h" 2>/dev/null | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' | head -n 1)"
  [ -n "$a" ] || a="$(getent ahostsv4 "$h" 2>/dev/null | awk '{print $1; exit}')"
  [ -n "$a" ] || a="$(python3 -I -c 'import socket, sys; print(socket.gethostbyname(sys.argv[1]))' "$h" 2>/dev/null)"
  [ -n "$a" ] || die "cannot resolve $h on this computer: give the profile an IP address as the server."
  echo "$a"
}

# A profile with its server pinned to an address. Inside the tunnel a name
# could not be looked up without the tunnel already being up, so a name is
# resolved once, here, and replaced. Where the protocol needs a server name
# for TLS and the profile gives none, the name is kept for that. The resolver
# (dns.server) is pinned the same way.
profile_pin() { # FILE — the pinned profile on stdout
  pin_exit "$1" | pin_dns "$1"
}

pin_exit() { # FILE — the exit's server pinned to an address, on stdout
  local f="$1" host ip
  if [ "$(jq -r 'has("endpoint")' "$f")" = true ]; then
    host="$(jq -r '.endpoint.peers[0].address' "$f")"
    case "$host" in \[*\]) host="${host#\[}"; host="${host%\]}" ;; esac
    ip="$(resolve_v4 "$host")"
    jq --arg a "$ip" '.endpoint.peers[0].address = $a' "$f"
  else
    host="$(jq -r '.outbound.server' "$f")"
    ip="$(resolve_v4 "$host")"
    jq --arg ip "$ip" --arg name "$host" \
      '.outbound.server = $ip | if (.outbound.tls.enabled // false) and ((.outbound.tls.server_name // "") == "") then .outbound.tls.server_name = $name else . end' "$f"
  fi
}

# The resolver's name, pinned as the exit's: resolved once, here, and kept as
# the name for TLS when the profile gives none. The dns of the file is what
# comes through the pipe: pin_exit leaves it as it is.
pin_dns() { # FILE — the profile on stdin, the pinned profile on stdout
  local h ip
  h="$(jq -r '.dns.server // ""' "$1")"
  if [ -n "$h" ] && ! printf '%s' "$h" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && ! printf '%s' "$h" | grep -q ':'; then
    ip="$(resolve_v4 "$h")"
    jq --arg ip "$ip" --arg name "$h" '.dns.server = $ip | if (.dns.name // "") == "" then .dns.name = $name else . end'
  else
    cat
  fi
}

# Validates a profile and stores it where profiles are kept. On a Mac the
# secret reaches `security` through its standard input, never through argv or
# a file of its own.
profile_store() { # FILE
  local f="$1" why keychain_add
  if ! why="$(profile_validate "$f")" || [ -n "$why" ]; then
    rm -f "$f"; die "this is not an exit profile: $why (the format is in the README)."
  fi
  if ! profile_pin "$f" > "$f.pinned"; then rm -f "$f" "$f.pinned"; exit 1; fi
  mv "$f.pinned" "$f"
  chmod 600 "$f"
  case "$PROFILE_STORE" in
    keychain)
      # The command for `security` is built on its standard input, with the
      # profile in single quotes; the profile never reaches argv.
      keychain_add="$(printf 'add-generic-password -U -s %s -a %s -w ' "$PROFILE_SERVICE" "$PROFILE_ACCOUNT")"
      { printf '%s' "$keychain_add"; printf "'"; tr -d '\n' < "$f" | sed "s/'/'\\\\''/g"; printf "'\n"; } \
        | /usr/bin/security -i >/dev/null 2>&1 || { rm -f "$f"; die "cannot write to the Keychain."; }
      ;;
    file)
      if [ "$PROFILE_STORE" = env ]; then die "AVS_PROFILE_JSON is set: the profile is that file, there is nothing to store."; fi
      (umask 077 && mkdir -p "$(dirname "$PROFILE_FILE")" && cp "$f" "$PROFILE_FILE") || { rm -f "$f"; die "cannot write $PROFILE_FILE."; }
      ;;
    env) ;;
  esac
  rm -f "$f"
}

cmd_profile() {
  case "${1:-}" in
    set)
      umask 077
      # In this shell, not in a substitution: the exit trap reads TMPDIR_KIT here.
      private_dir >/dev/null
      local f="$TMPDIR_KIT/profile"
      cat > "$f"
      [ "$PROFILE_STORE" = env ] && die "AVS_PROFILE_JSON is set: the profile is that file; put the JSON there instead."
      profile_store "$f"
      echo "The exit profile is in $(profile_where); its server is pinned to an address." ;;
    export)
      say "the profile leaves on stdout, encrypted (for example into the clipboard through pbcopy)."
      profile_read | secret_export
      ;;
    import)
      umask 077
      private_dir >/dev/null
      local f="$TMPDIR_KIT/import"
      secret_import > "$f"
      profile_store "$f"
      clipboard_clear
      echo "The exit profile is in $(profile_where); the clipboard is cleared." ;;
    *) usage 1 ;;
  esac
}

# ---- a tool's account -------------------------------------------------------

auth_blob() { # TOOL — the tool's state from the home volume, as a gzipped tar on stdout
  tool_load "$1"
  [ -n "${TOOL_STATE:-}" ] || die "$TOOL_NAME does not say where it keeps its account."
  # TOOL_STATE is a list of paths: meant to be split.
  # shellcheck disable=SC2046
  docker run --rm --network none -v "$HOME_VOLUME:/home/dev" --user "$(id -u):$(id -g)" --entrypoint tar \
    "$(tool_image "$1")" -C /home/dev -czf - $(printf '%s' "$TOOL_STATE" | sed 's|/home/dev/||g')
}

cmd_auth() { # TOOL export | import
  local tool="$1"
  tool_load "$tool"
  docker_ok
  case "${2:-}" in
    export)
      [ "$(signed_in "$tool")" = yes ] || die "there is no account state in the sandbox — sign in first: 'avs login $tool'."
      say "the account leaves on stdout, encrypted (for example into the clipboard through pbcopy)."
      auth_blob "$tool" | secret_export
      ;;
    import)
      docker volume inspect "$HOME_VOLUME" >/dev/null 2>&1 || die "the sandbox has not been created on this computer — run 'avs setup'."
      secret_import | docker run --rm -i --network none -v "$HOME_VOLUME:/home/dev" --user "$(id -u):$(id -g)" --entrypoint tar \
        "$(tool_image "$tool")" -C /home/dev -xzf -
      clipboard_clear
      echo "The account is in the home volume; the clipboard is cleared." ;;
    *) usage 1 ;;
  esac
}
