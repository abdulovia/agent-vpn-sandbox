# A tool the user brings. Copy it into this checkout with
#   avs tools add examples/tools/opencode.sh
# and run it with `avs opencode`. The fields are described in docs/tools.md.
TOOL_NAME="OpenCode"
TOOL_BIN="opencode"
# Run as root while the image is built. Pin the version. The built-in tools
# are installed without scripts; this one needs its postinstall to put its
# binary in place, so that is the trade-off made here.
TOOL_INSTALL="npm install -g --no-audit --no-fund opencode-ai@1.19.6"
TOOL_EXEC="opencode run"
TOOL_LOGIN="opencode auth login"
TOOL_STATE="/home/dev/.config/opencode /home/dev/.local/share/opencode"
TOOL_CONFIG="/home/dev/.config/opencode/opencode.json"
TOOL_SIGNED_IN='test -s /home/dev/.local/share/opencode/auth.json'
