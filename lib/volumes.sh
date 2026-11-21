# shellcheck shell=bash
# volumes.sh — heavy directories of a project on volumes.
# Files mounted from the host are 10–20 times slower than a volume for work
# with many small files. `avs volume add node_modules` moves such a directory
# into a volume that is mounted over it for every session of the project.

project_volume() { # PATH — the volume's name for a project directory
  printf '%s' "$PWD/$1" | shasum -a 256 | awk -v p="$PROJECT" '{printf "%s-vol-%s\n", p, substr($1, 1, 16)}'
}

# Prints "NAME TARGET" for every volume of this project.
project_volumes() {
  local list="$PWD/.avs-volumes" p
  [ -r "$list" ] || return 0
  sed -e 's|^\./||' -e 's|/$||' "$list" | grep -vE '^\s*(#|$)' \
    | while read -r p; do printf '%s /host%s/%s\n' "$(project_volume "$p")" "$PWD" "$p"; done
}

volume_path() { # prints the normalised relative path, or nothing
  local p="${1:-}"
  [ -n "$p" ] || return 1
  case "$p" in /*|*..*|*:*) return 1 ;; esac
  p="${p#./}"; p="${p%/}"
  [ -n "$p" ] && printf '%s' "$p"
}

cmd_volume() { # add PATH | list | remove PATH
  local cmd="${1:-}" p name list="$PWD/.avs-volumes" img="avs/base:$BASE_TAG"
  docker_ok
  docker image inspect "$img" >/dev/null 2>&1 || die "the images are not built — run 'avs setup' first."
  case "$cmd" in
    add)
      p="$(volume_path "${2:-}")" || die "name a directory inside the project: avs volume add node_modules"
      name="$(project_volume "$p")"
      if ! docker volume inspect "$name" >/dev/null 2>&1; then
        # A new volume belongs to root; the sessions run as the host's user.
        docker volume create "$name" >/dev/null \
          && docker run --rm --network none -v "$name:/v" --entrypoint chown "$img" "$(id -u):$(id -g)" /v >/dev/null \
          || die "cannot create the volume $name."
      fi
      if [ -d "$p" ] && [ -n "$(ls -A "$p" 2>/dev/null)" ]; then
        say "moving the content of $p into the volume; the old directory stays beside it as $p.local"
        docker run --rm --network none --user "$(id -u):$(id -g)" -v "$PWD:/src:ro" -v "$name:/dst" --entrypoint sh \
          "$img" -c "cp -a \"/src/$p/.\" /dst/" || die "cannot move $p into the volume."
        mv "$p" "$p.local"
      fi
      { [ -r "$list" ] && cat "$list"; printf '%s\n' "$p"; } | awk '!seen[$0]++' > "$list.new" && mv "$list.new" "$list"
      echo "The directory $p lives in the volume $name now (noted in $list)." ;;
    list)
      project_volumes | awk '{print $2 "  (" $1 ")"}'
      [ -r "$list" ] || echo "(no volumes in this project)" ;;
    remove)
      p="$(volume_path "${2:-}")" || die "name a directory: avs volume remove node_modules"
      name="$(project_volume "$p")"
      if docker volume inspect "$name" >/dev/null 2>&1; then
        if [ -n "$(docker run --rm --network none -v "$name:/v:ro" --entrypoint sh "$img" -c 'ls -A /v | head -n 1')" ]; then
          say "moving the content of the volume back into $p…"
          mkdir -p "$p"
          docker run --rm --network none --user "$(id -u):$(id -g)" -v "$name:/v:ro" -v "$PWD:/dst" --entrypoint sh \
            "$img" -c "cp -a \"/v/.\" \"/dst/$p/\"" || die "cannot move the files back out of the volume."
        fi
        docker volume rm "$name" >/dev/null
      fi
      if [ -r "$list" ]; then
        grep -vxF "$p" "$list" > "$list.new" || true; mv "$list.new" "$list"; [ -s "$list" ] || rm -f "$list"
      fi
      echo "The directory $p lives in the project on the host again." ;;
    *) usage 1 ;;
  esac
}
