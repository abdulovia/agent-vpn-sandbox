# Gemini CLI: what the launcher starts, how it signs in, where it keeps its state.
# The fields are described in docs/tools.md.
TOOL_NAME="Gemini CLI"
TOOL_BIN="gemini"
TOOL_EXEC="gemini --prompt"          # `avs exec gemini "…"`
# The sign-in: a Google account in the browser, or an API key in
# ~/.gemini/.env (GEMINI_API_KEY=...), which is the way on a machine without one.
TOOL_LOGIN="NO_BROWSER=true gemini"
TOOL_LOGIN_URL=""
TOOL_LOGIN_PORTS="25417"   # the port of its Google sign-in callback
TOOL_STATE="/home/dev/.gemini"       # `avs auth export gemini`
TOOL_CONFIG="/home/dev/.gemini/settings.json"
TOOL_SIGNED_IN='test -s /home/dev/.gemini/oauth_creds.json || grep -q "^GEMINI_API_KEY=." /home/dev/.gemini/.env 2>/dev/null'
