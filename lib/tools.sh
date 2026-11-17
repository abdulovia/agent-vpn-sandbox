# tools.sh — what a tool is and which image runs it.
#
# A tool is a directory tools/<id>/ with tool.sh, which sets:
#   TOOL_NAME         for messages
#   TOOL_BIN          the command
#   TOOL_EXEC         the same, unattended: `avs exec <id> "…"`
#   TOOL_LOGIN        the sign-in command, run inside the sandbox: `avs login <id>`
#   TOOL_LOGIN_URL    the page the sign-in needs in a browser, if any
#   TOOL_LOGIN_PORTS  ports the sign-in listens on for the browser's callback
#   TOOL_STATE        files in the home volume that carry the account
#   TOOL_CONFIG       the tool's configuration file
#   TOOL_SIGNED_IN    a shell test, true once signed in
# docs/tools.md describes the fields and what each built-in tool does.

tool_load() { # ID
  local f="$ROOT/tools/$1/tool.sh"
  [ -r "$f" ] || die "unknown tool: $1 (built in: $(tool_ids | tr '\n' ' '))"
  TOOL_ID="$1"
  . "$f"
}

tool_ids() { # the built-in tools, by name
  local d
  for d in "$ROOT"/tools/*/; do
    [ -f "${d}tool.sh" ] && basename "$d"
  done | sort
}

# The tool a bare `avs` starts: AVS_TOOL, else the first built-in by name.
default_tool() {
  if [ -n "${TOOL:-}" ]; then echo "$TOOL"; else tool_ids | head -n 1; fi
}

is_tool() { [ -f "$ROOT/tools/$1/tool.sh" ]; }

# The tool image changes with the base image and with anything in its directory.
tool_tag() { # ID
  local d="$ROOT/tools/$1"
  printf 'v%s' "$( { printf '%s\n' "$BASE_TAG"; find "$d" -type f ! -name README.md | sort | while read -r f; do printf '%s\n' "--- $f"; cat "$f"; done; } | shasum -a 256 | cut -c1-12 )"
}

tool_image() { echo "avs/$1:$(tool_tag "$1")"; }

# Exports the tags compose.yaml names the images by.
export_tags() { # TOOL
  local up
  up="$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
  export AVS_TUNNEL_TAG="$TUNNEL_TAG" AVS_BASE_TAG="$BASE_TAG" "AVS_${up}_TAG=$(tool_tag "$1")"
}

# ---- the tools command ------------------------------------------------------

cmd_tools() { # [list | info TOOL]
  case "${1:-list}" in
    list)
      local id where
      printf '%-10s %-22s %-9s %s\n' TOOL NAME ORIGIN COMMAND
      for id in $(tool_ids); do
        tool_load "$id"; where=built-in
        printf '%-10s %-22s %-9s %s\n' "$id" "$TOOL_NAME" "$where" "$TOOL_BIN"
      done ;;
    info)
      [ -n "${2:-}" ] || die "which tool? 'avs tools info claude'"
      tool_load "$2"
      echo "id:         $2"
      echo "name:       $TOOL_NAME"
      echo "command:    $TOOL_BIN"
      echo "unattended: $TOOL_EXEC"
      echo "sign-in:    ${TOOL_LOGIN:-none}"
      [ -z "${TOOL_LOGIN_URL:-}" ] || echo "  its page: $TOOL_LOGIN_URL"
      echo "state:      ${TOOL_STATE:-nothing in the home volume}"
      echo "config:     ${TOOL_CONFIG:-none}"
      case "$(signed_in "$2")" in
        yes)    echo "account:    signed in" ;;
        no)     echo "account:    not signed in — 'avs login $2'" ;;
        unknown) echo "account:    unknown" ;;
      esac ;;
    *) usage 1 ;;
  esac
}
