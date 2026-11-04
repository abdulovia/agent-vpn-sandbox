# First run of Codex CLI: a default configuration in CODEX_HOME.
mkdir -p "$CODEX_HOME"
if [ ! -e "$CODEX_HOME/config.toml" ] && [ -e /etc/avs/codex/config.toml ]; then
  cp /etc/avs/codex/config.toml "$CODEX_HOME/config.toml"
fi
