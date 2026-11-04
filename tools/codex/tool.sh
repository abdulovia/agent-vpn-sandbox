# Codex CLI: what the launcher starts, how it signs in, where it keeps its state.
# The fields are described in docs/tools.md.
TOOL_NAME="Codex CLI"
TOOL_BIN="codex"
TOOL_EXEC="codex exec"                    # `avs exec codex "…"`
TOOL_LOGIN="codex login --device-auth"    # `avs login codex`: a code entered on the page below
TOOL_LOGIN_URL="https://auth.openai.com/codex/device"
TOOL_LOGIN_PORTS=""
TOOL_STATE="/home/dev/.codex"             # `avs auth export codex`
TOOL_CONFIG="/home/dev/.codex/config.toml"
TOOL_SIGNED_IN='test -s /home/dev/.codex/auth.json'
