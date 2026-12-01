# shellcheck shell=bash
# login.sh — the browser step of a sign-in goes through the tunnel's own proxy.
#
# A VPN of the whole computer is not to be relied upon. Instead the tunnel is
# run with a SOCKS inbound, published on the computer's loopback only, and a
# temporary browser profile is forced through it. The proxy has no direct path
# by construction: if the tunnel fails, the page has no network.

LEAK_TEST_URL="https://browserleaks.com/ip"

browser_binary() { # prints the executable of a browser that can be pinned to a proxy
  local app b
  # Linux and WSL: the browsers that publish a command.
  for b in google-chrome google-chrome-stable chromium chromium-browser microsoft-edge brave-browser firefox; do
    if command -v "$b" >/dev/null 2>&1; then command -v "$b"; return 0; fi
  done
  # A Mac: the applications.
  for app in "Google Chrome" Chromium "Microsoft Edge" "Brave Browser" "Arc" "Vivaldi" Firefox; do
    for f in "/Applications/$app.app/Contents/MacOS/"* "$HOME/Applications/$app.app/Contents/MacOS/"*; do
      if [ -x "$f" ] && [ -f "$f" ]; then printf '%s\n' "$f"; return 0; fi
    done
  done
  return 1
}

is_firefox() { case "$1" in *Firefox|*firefox) return 0 ;; *) return 1 ;; esac; }

# Starts the temporary browser on a URL; further calls open the URL in the
# running browser when it is Chromium-based (Firefox is left on its first page).
open_login_browser() { # URL
  local bin url="$1" profile="$TMPDIR_KIT/browser-profile"
  bin="$(browser_binary)" || return 1
  mkdir -p "$profile"
  if is_firefox "$bin"; then
    if [ "$BROWSER_PID" -eq 0 ]; then
      cat > "$profile/user.js" <<EOF
user_pref("network.proxy.type", 1);
user_pref("network.proxy.socks", "127.0.0.1");
user_pref("network.proxy.socks_port", $SOCKS_PORT);
user_pref("network.proxy.socks_version", 5);
user_pref("network.proxy.socks_remote_dns", true);
user_pref("network.proxy.no_proxies_on", "");
user_pref("media.peerconnection.enabled", false);
user_pref("network.http.http3.enable", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
EOF
      "$bin" --no-remote --profile "$profile" "$url" >/dev/null 2>&1 &
      BROWSER_PID=$!
    fi
    return 0
  fi
  "$bin" --user-data-dir="$profile" --no-first-run --no-default-browser-check \
    --proxy-server="socks5://127.0.0.1:$SOCKS_PORT" \
    --proxy-bypass-list="<-loopback>" \
    --host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1" \
    --webrtc-ip-handling-policy=disable_non_proxied_udp \
    --force-webrtc-ip-handling-policy=disable_non_proxied_udp \
    --disable-quic \
    "$url" >/dev/null 2>&1 &
  if [ "$BROWSER_PID" -eq 0 ]; then BROWSER_PID=$!; fi
  return 0
}

close_login_browser() {
  [ "$BROWSER_PID" -ne 0 ] || return 0
  kill "$BROWSER_PID" 2>/dev/null || true
  BROWSER_PID=0
  return 0
}

# The ports a sign-in listens on for the browser's callback, published on the
# loopback: a compose file for this one tunnel.
write_login_ports() { # PORTS...
  local p
  [ "$#" -gt 0 ] || return 0
  umask 077
  mkdir -p "$RUNDIR"
  {
    echo "# Generated for one sign-in by \`avs login\`."
    echo "services:"
    echo "  tunnel:"
    echo "    ports:"
    for p in "$@"; do echo "      - \"127.0.0.1:$p:$p\""; done
  } > "$RUNDIR/compose.login.yaml"
  # shellcheck disable=SC2034
  AVS_LOGIN=1
}

cmd_login() { # TOOL
  local tool="$1" rc=0 via="proxy" bin
  tool_load "$tool"
  [ -n "${TOOL_LOGIN:-}" ] || die "$TOOL_NAME does not say how it signs in."
  docker_ok
  ensure_images "$tool"
  adopt_old_home "$tool"
  reap_stale
  load_profile
  if [ "$(live_sessions)" -ne 0 ]; then die "the sign-in recreates the tunnel with a proxy on the loopback: end the sessions first."; fi
  bin="$(browser_binary)" || bin=""
  if [ -z "$bin" ]; then
    via="mac"
    host_leaves_through_exit \
      || die "there is no browser here that can be pinned to the proxy, and this computer does not leave through the exit. Sign in on a computer with Chrome, Edge, Brave or Firefox, or switch a VPN of the whole computer to the same exit server for the time of the sign-in."
    say "warning: no browser can be pinned to the tunnel; the sign-in page will go through the VPN of the whole computer. Keep it on until the sign-in is done."
  fi
  if [ "$via" = proxy ]; then
    write_login_ports ${TOOL_LOGIN_PORTS:-}
    with_lock tunnel_create 1
    # The gate, through the very proxy the browser will use.
    if [ "$(curl -s --max-time 15 --socks5-hostname "127.0.0.1:$SOCKS_PORT" https://api.ipify.org || true)" != "$EXPECT_V4" ]; then
      die "the exit through the sign-in proxy is not confirmed: the browser is not opened.$(echo; tunnel_reason)"
    fi
  else
    tunnel_up
  fi
  umask 077
  TMPDIR_KIT="$(mktemp -d "${TMPDIR%/}/avs.XXXXXX")"
  if [ "$via" = proxy ]; then
    say "the exit through the sign-in proxy is confirmed. Opening a browser profile of its own: the leak test page first, then the sign-in page."
    open_login_browser "$LEAK_TEST_URL" || die "cannot start the browser through the proxy."
    sleep 4
    if [ -z "${TOOL_LOGIN_URL:-}" ]; then
      :   # the tool prints its own URL
    elif is_firefox "$bin"; then
      say "the sign-in page: $TOOL_LOGIN_URL — open it in this same Firefox window."
    else
      open_login_browser "$TOOL_LOGIN_URL"
    fi
  elif [ -n "${TOOL_LOGIN_URL:-}" ]; then
    say "the sign-in page: $TOOL_LOGIN_URL — open it in a browser yourself."
  fi
  say "sign in as $TOOL_NAME asks. The page must show the exit address and no other."
  tty=(-T); if [ -t 0 ]; then tty=(); fi
  compose run --rm ${tty[@]+"${tty[@]}"} "$tool" sh -c "$TOOL_LOGIN" || rc=$?
  close_login_browser
  rm -rf "$TMPDIR_KIT"; TMPDIR_KIT=""
  after_session
  if [ "$rc" -eq 0 ] && [ "$(signed_in "$tool")" = no ]; then
    say "the sign-in command ended, but $TOOL_NAME's account is not in the home volume: repeat 'avs login $tool'."
    rc=1
  fi
  if [ "$rc" -eq 0 ]; then
    echo "Signed in: the account is in the volume $HOME_VOLUME."
  else
    echo "The sign-in did not complete (exit $rc)."
  fi
  exit "$rc"
}
