# GitHub Copilot CLI: what the launcher starts, how it signs in, where it keeps
# its state. The fields are described in docs/tools.md.
TOOL_NAME="GitHub Copilot CLI"
TOOL_BIN="copilot"
# Unattended, the tools must be allowed up front: the sandbox is the fence.
TOOL_EXEC="copilot --prompt --allow-all-tools"   # `avs exec copilot "…"`
TOOL_LOGIN="copilot login --device-code"         # `avs login copilot`: a code entered on the page below
TOOL_LOGIN_URL="https://github.com/login/device"
TOOL_LOGIN_PORTS=""
TOOL_STATE="/home/dev/.copilot"      # `avs auth export copilot`
TOOL_CONFIG="/home/dev/.copilot/settings.json"
TOOL_SIGNED_IN='test -s /home/dev/.copilot/config.json'
