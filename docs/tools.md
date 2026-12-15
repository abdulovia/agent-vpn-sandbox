# Tools

A tool is what the launcher starts inside the sandbox: Claude Code, Codex CLI, Gemini CLI, GitHub Copilot CLI, OpenCode, Amp, Goose, and any CLI a user adds. To the launcher a tool is a small file with a few variables; to Docker it is an image built from the base image.

## The definition

`tools/<id>/tool.sh` for the built-ins, `tools.d/<id>.sh` for the others. The fields:

| Field | Meaning |
|---|---|
| `TOOL_NAME` | for messages. |
| `TOOL_BIN` | the command. The image's `CMD`. |
| `TOOL_EXEC` | the same, unattended: `avs exec <id> "…"` runs `TOOL_EXEC "…"`. |
| `TOOL_LOGIN` | the sign-in command, run inside the sandbox by `avs login <id>`. |
| `TOOL_LOGIN_URL` | the page the sign-in needs in a browser, if there is one. Opened in the temporary browser that goes through the tunnel's proxy. Empty when the tool prints its own URL. |
| `TOOL_LOGIN_PORTS` | ports the sign-in listens on for the browser's callback; published on the loopback for the life of the sign-in's tunnel. |
| `TOOL_STATE` | files in the home volume that carry the account: what `avs auth export` takes along. |
| `TOOL_CONFIG` | the tool's configuration file, for `avs config`. |
| `TOOL_SIGNED_IN` | a shell test, true once signed in; what `avs status` reports. Empty when the tool does not say. |
| `TOOL_INSTALL` | only for a user's tool: the command that installs it in its image, run as root while the image is built. |

**The file is a list of literal assignments.** `TOOL_<FIELD>=word`, or a value in quotes where it has spaces: `"…"` holds nothing a shell would expand, `'…'` anything but a quote of its own. A `#` after a blank starts a comment. The launcher in Go parses the file and the shell launcher sources it, and the two must read the same values ([the decision record](decisions/0001-the-launcher-in-go.md)): an expansion, a command, or anything else on a line is refused, and the line is named. `TOOL_SIGNED_IN`, `TOOL_LOGIN` and `TOOL_EXEC` are commands, and they run inside the tool's image — never on the host, where the file was read.

## The built-ins

| Tool | Install | Sign-in inside the sandbox | State | Its own sandbox in the container |
|---|---|---|---|---|
| **Claude Code** (`claude`) | From the package's lockfile (`tools/claude/package.json`), without scripts. The postinstall only copies the platform's binary over a placeholder, so the Dockerfile links the binary directly. Updates are disabled: the version is the lockfile's. | `claude setup-token`: a long-lived token. The tool prints a URL, the user opens it in the proxied browser, and pastes the code back. | `~/.claude`, `~/.claude.json` | bubblewrap: works, with `socat` in its image for the bridges a sandboxed command reaches its allowed domains through. `test/tools/claude.sh`, run by `avs verify claude`, checks that the sandbox can be enabled here — what it needs is there, by `claude sandbox status`. Whether a sandboxed command writes inside the workspace and not outside it needs a session, so an account (#11). |
| **Codex CLI** (`codex`) | From the package's lockfile (`tools/codex/package.json`), without scripts. A default `config.toml` (`workspace-write`, network on inside the sandbox, the token as a file) is seeded into `CODEX_HOME` on the first run. | `codex login --device-auth`: a device code entered on a page, opened in the proxied browser. | `~/.codex` | bubblewrap: works; `test/tools/codex.sh` checks it by effects. |
| **Gemini CLI** (`gemini`) | From the package's lockfile (`tools/gemini/package.json`), without scripts. | An API key: `GEMINI_API_KEY=…` in `~/.gemini/.env`, written from a shell inside the sandbox (`avs shell gemini`). Or a Google account: `avs login gemini` runs the CLI with `NO_BROWSER=true`, which prints the URL; the callback port is published for it. | `~/.gemini` | Its optional sandbox needs Docker or Podman of its own; inside, the container is the fence. |
| **GitHub Copilot CLI** (`copilot`) | From the package's lockfile (`tools/copilot/package.json`), without scripts. Updates are disabled: the version is the lockfile's. | `copilot login --device-code`: a device code entered on a page, opened in the proxied browser. A fine-grained token with the "Copilot Requests" permission works too (`COPILOT_GITHUB_TOKEN`). | `~/.copilot` | — |
| **OpenCode** (`opencode`) | From the package's lockfile (`tools/opencode/package.json`), without scripts. The command is linked to the platform package's binary. | `opencode auth login` | `~/.config/opencode`, `~/.local/share/opencode` | — |
| **Amp** (`amp`) | From the package's lockfile (`tools/amp/package.json`), without scripts. The postinstall only links the binary of the platform's package over a placeholder, so the Dockerfile links that binary directly. The check for a newer version, which would install it in place, is off (`AMP_SKIP_UPDATE_CHECK=1`). | `amp login`: it prints its page — with a token of its own in the URL — and takes the code the page shows back, or listens for the page's callback on one of ten ports, published for the sign-in. Not tried end to end: that needs an account. | `~/.config/amp`, `~/.local/share/amp` (the account is in `secrets.json`) | — |
| **Goose** (`goose`) | From the package's lockfile (`tools/goose/package.json`), without scripts — its packages have none. The command is linked to the platform package's binary. No keyring daemon here, so its secrets go to a file in its home (`GOOSE_DISABLE_KEYRING=1`); its telemetry is off (`GOOSE_TELEMETRY_OFF=1`). It writes a log file under its home at every start, and fetches a catalogue of models in the background. | `goose configure`: the provider and its key are entered in its own prompt; some providers sign in with a device code, and the one through OpenRouter listens for its page's callback on port 3000, published for the sign-in. A provider whose sign-in listens on a port of its own choosing cannot receive the callback here: use a key with those. Not tried end to end: that needs an account. | `~/.config/goose` (the key is in `secrets.yaml`) | — |

The tools' versions are in their lockfiles; [Dependabot](https://github.com/abdulovia/agent-vpn-sandbox/blob/main/.github/dependabot.yml) proposes updates.

The unattended forms: `claude -p`, `codex exec`, `gemini --prompt`, `copilot --prompt --allow-all-tools`. The permissions a tool asks for by hand are allowed up front for Copilot, because there is nobody to ask: the sandbox is the fence. For the others the tool's defaults apply; `avs config` opens the tool's own configuration.

## A tool the user brings

[`examples/tools/qwen-code.sh`](../examples/tools/qwen-code.sh) is the example:

```sh
TOOL_NAME="Qwen Code"
TOOL_BIN="qwen"
TOOL_INSTALL="npm install -g --no-audit --no-fund @qwen-code/qwen-code@0.29.1"
TOOL_EXEC="qwen"
TOOL_STATE="/home/dev/.qwen"
TOOL_CONFIG="/home/dev/.qwen/settings.json"
TOOL_SIGNED_IN='test -s /home/dev/.qwen/oauth_creds.json'
```

```
avs tools add examples/tools/qwen-code.sh      # copies it to tools.d/qwen-code.sh
avs qwen-code                                  # its image is built on the first run
avs tools remove qwen-code
```

The file's name is the tool's id: lowercase letters, digits and hyphens. `avs tools add` generates the image's Dockerfile and the compose entry (extending the `tool` service, the shape every tool service has); both are regenerated on every add and remove, and `tools.d/` is git-ignored.

Two things to decide in `TOOL_INSTALL`:

- **Pin the version.** The built-ins are installed from lockfiles; a user's tool gets what its command installs, so name the version.
- **Install scripts.** The built-ins run none (`--ignore-scripts`), which is the safer default; where a postinstall would only put the platform's binary in place, the image links that binary by hand (Claude Code, OpenCode). A tool of your own runs whatever its command runs, and the file says so when that matters.

`TOOL_INSTALL` runs as root while the image is built. Nothing it writes under `/home/dev` may stay there owned by root: a fresh home volume copies the image's `/home/dev` and the sessions run as another user.

**The sign-in.** Qwen Code is the example and not a built-in because of it: the tool signs in inside its own interface, and there is no sign-in command for `avs login` to run, nor a page it could open through the tunnel's proxy. Whatever that interface opens, it opens from where you are. The sandbox carries the account from then on; its making is not its own.

## Adding a built-in

1. `tools/<id>/package.json` naming the package and its exact version; then the lockfile, from the same Node image the base uses:
   ```
   docker run --rm -v "$PWD/tools/<id>:/w" -w /w node:22-bookworm-slim@<digest> \
     npm install --package-lock-only --ignore-scripts --no-audit --no-fund
   ```
2. `tools/<id>/Dockerfile`, after the pattern of the others: `FROM avs/base`, `npm ci --ignore-scripts`, the command linked into `/usr/local/bin`, the version check run as the user the container runs as.
3. `tools/<id>/tool.sh` with the fields above.
4. The service in `compose.yaml`, merging `x-tool`.
5. `test/tools/<id>.sh` when the tool has a sandbox of its own worth checking by effects; `avs verify <id>` runs it.
6. A row in the README's table, and one here.

A CLI qualifies as a built-in when its sign-in works inside the sandbox without a browser callback the sandbox cannot receive, and when it runs on Linux arm64 and x86. The rest is `tools.d`.
