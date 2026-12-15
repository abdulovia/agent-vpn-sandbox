# Contributing

agent-vpn-sandbox is small on purpose: a launcher in bash, two small images, a few tools' images, and tests that prove the claim. Contributions that keep it that way are welcome.

## Development setup

```
git clone https://github.com/abdulovia/agent-vpn-sandbox.git
cd agent-vpn-sandbox
PREFIX="$HOME/.local" ./install.sh     # the shims; or run ./agent-vpn-sandbox directly
avs doctor                             # what is missing on this computer
```

To run a session you need an exit server; to work on the code you do not — the tests below need only Docker.

## Tests

| Command | What it needs | What it proves |
|---|---|---|
| `test/lint.sh` | Docker, or shellcheck | every shell script clean at shellcheck's strictest level; the public audit; compose accepts the files; the workflows pass actionlint |
| `test/profiles.sh` | Docker | every example profile renders to a config sing-box accepts, and the bad shapes are refused |
| `test/build.sh` | Docker, the network, jq | every image builds from the files as they are — in one build where compose prints its bake definition, one after another elsewhere |
| `test/ci.sh` | Docker, the network, about five minutes | the whole thing end to end against a WireGuard peer created for the test: a session shows the tunnel's address, `verify` passes, Claude Code's own sandbox can be enabled, the sign-in proxy leaves through the tunnel, a wrong key fails closed, the launcher's life cycle, and the tools a project needs |
| `test/launcher.sh`, `test/tool.sh`, `test/sandbox.sh`, `test/failures.sh`, `test/storm.sh` | an exit profile | the same against a real exit server |
| `test/codex-sandbox.sh`, `test/codex-session.sh` | an exit profile; the second also an account | Codex CLI's own sandbox by effects; a real session, judged by effects |
| `test/ci.sh --only go` | Docker, the network, Go | a session from the launcher in Go shows the tunnel's address, answers with its own exit status, and leaves nothing behind |
| `go test ./...` | Go | the launcher in Go: its pure parts — the fingerprints of the images, the profile, a tool's definition, the environment compose is given, the volumes of a project |
| `test/parity.sh` | Go, Docker, an exit profile | the Go launcher and the shell one print the same `status`, `doctor` and `down`, byte for byte, from the same checkout |

`test/ci.sh` runs the peer in a container where Docker Desktop is, on the host itself on Linux (with `sudo`). Its stages have names (`session`, `names`, `verify`, `claude-sandbox`, `proxy`, `wrong-key`, `launcher`, `tool`, `go`), and `--only` or `--skip` chooses among them: in CI it is `e2e` (`--skip launcher,go`) and `e2e: launcher` (`--only launcher`) in parallel, and `go` (`--only go`) from the Go job, which has the toolchain. Each stage says how long the one before it took. `test/sandbox.sh TOOL` is what the `claude-sandbox` stage runs: `test/tools/<tool>.sh` over a tunnel of its own, for a tool the `verify` stage does not cover.

Nothing of the sandbox keeps running after a test: each script ends with a teardown, however it ends.

## What to follow

- **The security claim comes first.** A change that touches the tunnel, the firewall, the seccomp profiles or the gates needs a test that would have failed without it, and a line in [docs/design.md](docs/design.md) if it changes how something works. A new way out of the namespace goes into `test/storm.py` next to the others.
- **No secrets, no personal data, no vendor emphasis.** `test/audit-public.sh` runs in CI and fails on a home path, a public address, a key, or a company's name outside the tools' own files. Never commit a profile, an address of your own, or a capture.
- **Images are built from lockfiles without install scripts**, base images pinned by digest. A tool that needs otherwise says so in its definition.
- **bash 3.2** is the floor for the launcher (what macOS ships): no `mapfile`, no associative arrays, `${arr[@]+"${arr[@]}"}` for arrays that may be empty. Shellcheck enforces the rest.
- **The launcher is moving to Go.** [The decision record](docs/decisions/0001-the-launcher-in-go.md) says why and in what order. From it on, `agent-vpn-sandbox` and `lib/` take fixes only: a new command is written in Go (`cmd/avs-go`, `internal/launcher/`) and keeps the shell launcher's contract — the same files, the `AVS_*` variables, the names and the tags of the images — which `test/parity.sh` holds. The Go stays idiomatic and small, on the standard library until a step needs more, **and it holds no shell**: no `sh -c` or `bash -c` on the host, no shell program as a string literal — `test/lint.sh` refuses both — and a tool's definition is parsed, not sourced. The one exception is a definition's own command, sent to the shell of the tool's image; the line that does it says why. The images and their entry points are not frozen: they are not the launcher.
- **Commit messages** name the part and say what changed: `tunnel: …`, `launcher: …`, `go: …`, `tools: …`, `test: …`, `docs: …`, `ci: …`. One change per commit.
- **English** in code and comments, with the why next to the what. The README is translated ([below](#documentation)); the code is not.

## Pull requests

1. Open an issue first for anything larger than a fix: the design is small, and a change in it is worth a word before the code.
2. Fork, branch from `main`, make your change with its test.
3. `test/lint.sh` must pass locally; CI runs lint, the profiles, the Go module, the build and the end to end.
4. The pull request template asks what the change is for and how you know it works.

## Adding things

- **A tool**: a built-in follows [docs/tools.md](docs/tools.md); a tool of your own is `avs tools add` — and a definition worth sharing belongs in `examples/tools/`.
- **An exit server kind**: an example in `examples/profiles/`, a line in `docs/profiles.md`, and `test/profiles.sh` covers it from then on.
- **A platform**: the launcher keeps its differences in a few places ([docs/design.md](docs/design.md)); a report of what works and what does not is as welcome as a fix.

## Documentation

The README is the source; `README.ru.md`, `README.zh-CN.md` and `README.es.md` follow it. A translation states the release it follows; when the English README changes, update the translations in the same pull request when you can, or leave a note in the pull request that they lag. Other documents are in English only.

## Questions and reports

[Issues](https://github.com/abdulovia/agent-vpn-sandbox/issues) for bugs and features, [Discussions](https://github.com/abdulovia/agent-vpn-sandbox/discussions) for questions and show-and-tell. A vulnerability goes to [SECURITY.md](SECURITY.md), never to a public issue.
