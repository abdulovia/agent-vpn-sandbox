# Claude Code: what the launcher starts, how it signs in, where it keeps its state.
# The fields are described in docs/tools.md.
TOOL_NAME="Claude Code"
TOOL_BIN="claude"
TOOL_EXEC="claude -p"                # `avs exec claude "…"`
TOOL_LOGIN="claude setup-token"      # `avs login claude`: a long-lived token; a code is pasted back
TOOL_LOGIN_URL=""
TOOL_LOGIN_PORTS=""
TOOL_STATE="/home/dev/.claude /home/dev/.claude.json"   # `avs auth export claude`
TOOL_CONFIG="/home/dev/.claude/settings.json"
TOOL_SIGNED_IN='test -s /home/dev/.claude/.credentials.json'
