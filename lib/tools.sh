# shellcheck shell=bash
# tools.sh — what a tool is and which image runs it.
#
# A tool is a file that sets a few variables, a command, and where the tool
# keeps its state:
#   TOOL_NAME         for messages
#   TOOL_BIN          the command
#   TOOL_EXEC         the same, unattended: `avs exec <id> "…"`
#   TOOL_LOGIN        the sign-in command, run inside the sandbox: `avs login <id>`
#   TOOL_LOGIN_URL    the page the sign-in needs in a browser, if any
#   TOOL_LOGIN_PORTS  ports the sign-in listens on for the browser's callback
#   TOOL_STATE        files in the home volume that carry the account
#   TOOL_CONFIG       the tool's configuration file
#   TOOL_SIGNED_IN    a shell test, true once signed in
#
# The built-in ones are tools/<id>/tool.sh, with a Dockerfile of their own.
# Any other CLI is tools.d/<id>.sh, added with `avs tools add`, which also
# sets TOOL_INSTALL: the command that installs the tool in its image. What the
# image and compose need around it is generated. docs/tools.md has both.

# Forgets the tool loaded before: every TOOL_* variable. A definition file sets
# what it sets; a field it leaves out stays unset, as in a launcher that loads
# one tool only — not another tool's. What copies a tool's account into its own
# home volume (adopt_old_home) takes what TOOL_STATE names.
# shellcheck disable=SC2086
tool_forget() { unset ${!TOOL_@}; }

tool_load() { # ID
  local f=""
  if [ -f "$ROOT/tools/$1/tool.sh" ]; then f="$ROOT/tools/$1/tool.sh"
  elif [ -f "$ROOT/tools.d/$1.sh" ]; then f="$ROOT/tools.d/$1.sh"
  else die "unknown tool: $1 (known: $(tool_ids | tr '\n' ' '))"
  fi
  tool_forget
  # shellcheck disable=SC2034
  TOOL_ID="$1"
  # A definition file sets variables; the shellcheck directive cannot follow it.
  # shellcheck disable=SC1090
  . "$f"
  # The tool's own home volume: the one compose mounts at /home/dev from now on.
  HOME_VOLUME="$(home_volume "$1")"
  export AVS_HOME_VOLUME="$HOME_VOLUME"
}

# A computer that used an earlier version has one home volume shared by every
# tool (avs-home). A tool's own volume starts as a copy of what was the tool's
# in it — its state and its configuration, nothing of another tool's. The old
# volume stays as it is.
adopt_old_home() { # TOOL (after tool_load, once its image exists)
  local old="$PROJECT-home" rc=0
  docker volume inspect "$HOME_VOLUME" >/dev/null 2>&1 && return 0
  docker volume inspect "$old" >/dev/null 2>&1 || return 0
  # The new volume is made by Docker from the image's /home/dev, with its
  # owner and mode, as every home volume is: the copy runs with it mounted there.
  # A path that is the home itself is every tool's — a tool whose configuration
  # file sits directly in the home names it — and nothing of it is copied: the
  # whole shared home in one tool's volume is the thing one volume per tool is
  # for. A path the old home has not got is not a failure; only a copy that
  # fails is (#58).
  # TOOL_STATE is a list of paths: meant to be split.
  # shellcheck disable=SC2086
  docker run --rm --network none --user "$(id -u):$(id -g)" -v "$old:/old:ro" -v "$HOME_VOLUME:/home/dev" \
    --entrypoint sh "$(tool_image "$1")" -c '
      for p do
        r="${p#/home/dev}"
        [ -n "$r" ] || continue
        [ -e "/old$r" ] || continue
        mkdir -p "/home/dev$(dirname "$r")" && cp -a "/old$r" "/home/dev$r" || exit 1
      done' sh $TOOL_STATE ${TOOL_CONFIG:+$(dirname "$TOOL_CONFIG")} || rc=$?
  [ "$rc" -eq 0 ] || say "the state of $TOOL_NAME was not copied from the home volume of an earlier version ($old): $HOME_VOLUME starts empty."
  return 0
}

# What to say while the shared home volume of an earlier version is still on
# the computer: nothing reads it any more.
old_home_note() {
  docker volume inspect "$PROJECT-home" >/dev/null 2>&1 || return 0
  echo "the home volume of an earlier version ($PROJECT-home) is still there, and nothing reads it now: remove it once every tool has what it needs — docker volume rm $PROJECT-home"
}

user_tool_ids() { # the tools the user added, by name
  local f
  for f in "$ROOT"/tools.d/*.sh; do
    [ -e "$f" ] && basename "$f" .sh
  done | sort
}

tool_ids() { # every tool, by name (an id is unique: `tools add` refuses a built-in's)
  { local d; for d in "$ROOT"/tools/*/; do [ -f "${d}tool.sh" ] && basename "$d"; done; user_tool_ids; } | sort
}

# The tool a bare `avs` starts: AVS_TOOL, else Claude Code. Named, not "the
# first built-in by name" any more: Amp sorts before Claude Code, and a bare
# `avs` keeps starting what it started.
DEFAULT_TOOL=claude
default_tool() {
  if [ -n "${TOOL:-}" ]; then echo "$TOOL"; else echo "$DEFAULT_TOOL"; fi
}

is_tool() { [ -f "$ROOT/tools/$1/tool.sh" ] || [ -f "$ROOT/tools.d/$1.sh" ]; }

# The tool image changes with the base image and with anything that goes into
# it: for a built-in, every file of its directory; for a user's tool, its file.
# Each under its path from the checkout, not from the root of the computer: the
# same files are the same image wherever the checkout is (#52).
tool_tag() { # ID
  local d="$ROOT/tools/$1" f="$ROOT/tools.d/$1.sh"
  if [ -f "$d/tool.sh" ]; then
    printf 'v%s' "$( { printf '%s\n' "$BASE_TAG"; find "$d" -type f ! -name README.md | sort | while read -r part; do printf '%s\n' "--- ${part#"$ROOT/"}"; cat "$part"; done; } | $SHA256 | cut -c1-12 )"
  else
    printf 'v%s' "$( { printf '%s\n' "$BASE_TAG" "--- ${f#"$ROOT/"}"; cat "$f"; } | $SHA256 | cut -c1-12 )"
  fi
}

tool_image() { echo "avs/$1:$(tool_tag "$1")"; }

# Exports the tags compose.yaml names the images by.
export_tags() { # TOOL
  local up
  up="$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
  export AVS_TUNNEL_TAG="$TUNNEL_TAG" AVS_BASE_TAG="$BASE_TAG" "AVS_${up}_TAG=$(tool_tag "$1")"
}

# ---- tools.d: what a user's tool needs around its file ----------------------

# The image of a user's tool: the base image, then TOOL_INSTALL, then the command.
write_user_tool() { # ID (after tool_load)
  local id="$1"
  mkdir -p "$ROOT/tools.d/$id"
  cat > "$ROOT/tools.d/$id/Dockerfile" <<EOF
# Generated from tools.d/$id.sh by \`avs tools add\`: change that file, not this one.
ARG BASE_TAG
FROM avs/base:\${BASE_TAG}

USER root
RUN <<'AVS_INSTALL'
$TOOL_INSTALL
AVS_INSTALL

USER 501:20
CMD ["$TOOL_BIN"]
EOF
}

# The compose file the launcher adds to its own for the user's tools.
write_user_compose() {
  local f="$ROOT/tools.d/compose.yaml" id up
  if [ -z "$(user_tool_ids)" ]; then rm -f "$f"; return 0; fi
  {
    echo "# Generated by \`avs tools add\` and \`avs tools remove\`: change tools.d/*.sh, not this file."
    echo "services:"
    for id in $(user_tool_ids); do
      up="$(printf '%s' "$id" | tr 'a-z-' 'A-Z_')"
      cat <<EOF
  $id:
    extends:
      file: $ROOT/compose.yaml
      service: tool
    depends_on:
      tunnel:
        condition: service_healthy
    build:
      context: .
      dockerfile: tools.d/$id/Dockerfile
      args:
        BASE_TAG: \${AVS_BASE_TAG:?}
    image: avs/$id:\${AVS_${up}_TAG:?}
EOF
    done
  } > "$f"
}

# ---- the tools command ------------------------------------------------------

cmd_tools() { # [list | info TOOL | add FILE | remove TOOL]
  local id where src img
  case "${1:-list}" in
    list)
      printf '%-10s %-22s %-9s %s\n' TOOL NAME ORIGIN COMMAND
      for id in $(tool_ids); do
        tool_load "$id"; where=built-in
        [ -f "$ROOT/tools.d/$id.sh" ] && where=tools.d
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
    add)
      src="${2:-}"
      [ -r "$src" ] || die "usage: avs tools add path/to/the-tool.sh (an example: examples/tools/qwen-code.sh)"
      id="$(basename "$src" .sh)"
      case "$id" in ''|*[!a-z0-9-]*) die "the file's name is the tool's id: lowercase letters, digits and hyphens." ;; esac
      [ -f "$ROOT/tools/$id/tool.sh" ] && die "$id is built in already."
      tool_forget
      # The user's own file: the shellcheck directive cannot follow it.
      # shellcheck disable=SC1090
      . "$src"
      [ -n "${TOOL_NAME:-}" ] && [ -n "${TOOL_BIN:-}" ] && [ -n "${TOOL_INSTALL:-}" ] \
        || die "the file must set TOOL_NAME, TOOL_BIN and TOOL_INSTALL."
      mkdir -p "$ROOT/tools.d"
      cp "$src" "$ROOT/tools.d/$id.sh"
      write_user_tool "$id"
      write_user_compose
      echo "$TOOL_NAME is a tool of this checkout now: 'avs $id'. Its image is built on the first run." ;;
    remove)
      id="${2:-}"
      [ -f "$ROOT/tools.d/$id.sh" ] || die "no such tool in tools.d: ${id:-none given}"
      img="avs/$id:$(tool_tag "$id")"
      rm -f "$ROOT/tools.d/$id.sh"
      rm -rf "$ROOT/tools.d/$id"
      write_user_compose
      docker rmi "$img" >/dev/null 2>&1 || true
      echo "Removed $id; its account state stays in the home volume." ;;
    *) usage 1 ;;
  esac
}
