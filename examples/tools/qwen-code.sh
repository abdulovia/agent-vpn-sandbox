# A tool the user brings. Copy it into this checkout with
#   avs tools add examples/tools/qwen-code.sh
# and run it with `avs qwen-code`. The fields are described in docs/tools.md.
TOOL_NAME="Qwen Code"
TOOL_BIN="qwen"
# Run as root while the image is built. Pin the version. The built-in tools
# are installed from lockfiles, without scripts; a tool of your own gets
# what its command installs, so it is one you trust.
TOOL_INSTALL="npm install -g --no-audit --no-fund @qwen-code/qwen-code@0.29.1"
# Unattended (`avs exec qwen-code "…"`): the prompt as the command's own
# argument is one shot.
TOOL_EXEC="qwen"
# This tool signs in from inside its own interface, under the --auth-type it
# offers; it has no sign-in command, so TOOL_LOGIN is left out and
# `avs login qwen-code` says so. Its account and settings are in the home
# volume all the same.
TOOL_STATE="/home/dev/.qwen"
TOOL_CONFIG="/home/dev/.qwen/settings.json"
TOOL_SIGNED_IN='test -s /home/dev/.qwen/oauth_creds.json'
