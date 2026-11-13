# secrets.sh — carrying secrets to another computer, and the exit profile.
# stdin and stdout carry the data (so the commands can sit in a pipeline with
# pbcopy/pbpaste); the passphrase always comes from the terminal; files that
# hold a secret live only in the private temporary directory.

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

clipboard_clear() { command -v pbcopy >/dev/null 2>&1 && pbcopy < /dev/null 2>/dev/null || true; }

secret_export() { # stdin: the secret; stdout: the encrypted blob
  local p1 p2
  [ -n "$TMPDIR_KIT" ] || { umask 077; TMPDIR_KIT="$(mktemp -d "${TMPDIR%/}/avs.XXXXXX")"; }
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
  [ -n "$TMPDIR_KIT" ] || { umask 077; TMPDIR_KIT="$(mktemp -d "${TMPDIR%/}/avs.XXXXXX")"; }
  cat > "$TMPDIR_KIT/enc"
  passphrase p "Passphrase to carry it over"
  printf '%s' "$p" > "$TMPDIR_KIT/pass"
  "$OPENSSL" enc "${CIPHER_ARGS[@]}" -d -in "$TMPDIR_KIT/enc" -pass file:"$TMPDIR_KIT/pass" || rc=$?
  rm -f "$TMPDIR_KIT/enc" "$TMPDIR_KIT/pass"
  if [ "$rc" -ne 0 ]; then die "cannot decrypt: a wrong passphrase, or damaged data."; fi
}

# ---- the exit profile -------------------------------------------------------

profile_read() { # prints the profile: the JSON file, or the Keychain item
  if [ -n "$PROFILE_JSON" ]; then cat "$PROFILE_JSON"; else
    /usr/bin/security find-generic-password -s "$PROFILE_SERVICE" -a "$PROFILE_ACCOUNT" -w 2>/dev/null
  fi
}

# A profile is {"exit": {"ipv4": …, "ipv6": …}, "outbound": {one sing-box
# outbound}}. Prints what is wrong with one, or nothing.
profile_validate() { # FILE
  local f="$1" v
  v="$(profile_field exit.ipv4 "$f")" || { echo "exit.ipv4 is missing: the address the outside world must see"; return 1; }
  printf '%s' "$v" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || { echo "exit.ipv4 is not an IPv4 address"; return 1; }
  v="$(profile_field outbound.type "$f")" || { echo "outbound.type is missing"; return 1; }
  if ! grep -qx -- "$v" "$ROOT/shared/outbound-types"; then
    echo "outbound.type \"$v\" is not one of the single-server kinds (shared/outbound-types)"; return 1
  fi
  v="$(profile_field outbound.server "$f")" || { echo "outbound.server is missing"; return 1; }
  v="$(profile_field outbound.server_port "$f")" || { echo "outbound.server_port is missing"; return 1; }
  case "$v" in ''|*[!0-9]*) echo "outbound.server_port is not a number"; return 1 ;; esac
  return 0
}

# Validates a profile and stores it in the Keychain. The secret reaches
# `security` through its standard input, never through argv or a file of its own.
profile_store() { # FILE
  local f="$1" why
  if ! why="$(profile_validate "$f")" || [ -n "$why" ]; then
    rm -f "$f"; die "this is not an exit profile: $why (the format is in the README)."
  fi
  /usr/bin/security -i > /dev/null 2>&1 <<EOF || { rm -f "$f"; die "cannot write to the Keychain."; }
add-generic-password -U -s $PROFILE_SERVICE -a $PROFILE_ACCOUNT -w '$(tr -d '\n' < "$f")'
EOF
  rm -f "$f"
}

cmd_profile() {
  case "${1:-}" in
    set)
      umask 077
      local f; f="$(mktemp "${TMPDIR%/}/avs-profile.XXXXXX")"
      cat > "$f"
      profile_store "$f"
      echo "The exit profile is in the Keychain ($PROFILE_SERVICE / $PROFILE_ACCOUNT)." ;;
    export)
      say "the profile leaves on stdout, encrypted (for example into the clipboard through pbcopy)."
      profile_read | secret_export
      ;;
    import)
      umask 077
      local f; f="$(mktemp "${TMPDIR%/}/avs-import.XXXXXX")"
      secret_import > "$f"
      profile_store "$f"
      clipboard_clear
      echo "The exit profile is in the Keychain; the clipboard is cleared." ;;
    *) usage 1 ;;
  esac
}

# ---- a tool's account -------------------------------------------------------

auth_blob() { # TOOL — the tool's state from the home volume, as a gzipped tar on stdout
  tool_load "$1"
  [ -n "${TOOL_STATE:-}" ] || die "$TOOL_NAME does not say where it keeps its account."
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
