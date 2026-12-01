# OpenCode: what the launcher starts, how it signs in, where it keeps its state.
# The fields are described in docs/tools.md.
TOOL_NAME="OpenCode"
TOOL_BIN="opencode"
TOOL_EXEC="opencode run"             # `avs exec opencode "…"`
TOOL_LOGIN="opencode auth login"     # `avs login opencode`
TOOL_LOGIN_URL=""
TOOL_LOGIN_PORTS=""
TOOL_STATE="/home/dev/.config/opencode /home/dev/.local/share/opencode"
TOOL_CONFIG="/home/dev/.config/opencode/opencode.json"
TOOL_SIGNED_IN='test -s /home/dev/.local/share/opencode/auth.json'
