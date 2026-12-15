# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), the versions [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- The launcher in Go begins (#31), with the RFC (#30) accepted: a decision record in `docs/decisions/0001-the-launcher-in-go.md` — why Go for the launcher and the tests, why the images stay as they are, what the move costs and what it must not lose — and, from this release on, the shell launcher takes fixes only. `go build ./cmd/avs-go` gives an `avs-go` that answers `status`, `doctor` and `down` with the shell launcher's output, byte for byte, from the same checkout, profile and images; CI builds it for linux, darwin and windows on amd64 and arm64, runs its three commands on Windows, and `test/parity.sh` holds the two launchers against each other. The Go holds no shell — a definition is parsed, not sourced, and nothing runs through `sh -c` — and the lint refuses it; the decision record says why. Sign-in, `verify` and the rest stay with `agent-vpn-sandbox`, and nothing changes for a person who runs the script from a clone.
- A session from the launcher in Go: `avs-go run TOOL [args…]`, `avs-go exec TOOL "prompt"` and `avs-go shell [-c CMD]` start a tool in the sandbox as the shell launcher does — the tunnel brought up under the launcher's lock and never recreated under a running session, the exit confirmed before anything starts, a terminal handed to the session when the launcher has one, the session's exit status as the launch's, and the tunnel gone with the last session or kept warm for the idle timeout. The life of the tunnel is the program's own, with no shell in it: the helper that stops a tunnel kept warm is the binary itself. `test/ci.sh` has a `go` stage for it, run from the Go job.

### Changed
- `test/lint.sh` passes with a current shellcheck again (#59). Twenty-four `… | grep -q` pipes under pipefail — in the tests only — keep the output and read it now (`grep -q … <<<"$out"`): under pipefail such a pipeline reports a failure where the match was found, once the writer is cut off by the reader's leaving early. The pinned image is shellcheck 0.12.0's, by its digest, so CI and a current shellcheck on a computer refuse the same things.
- CI builds every image in one build (#60). `test/build.sh` asks compose what it builds, as BuildKit's bake takes it, and the base a tool's image starts from is a context of the same build: the tools wait for it, then build in parallel. The build job took 3 min 49 s, one image after another, and takes 1 min 54 s now, from real runs; a new image's install is no longer added to the job's time, but made beside the others'. Where compose prints no bake definition (before v2.34), the images are built one after another, as before.

### Fixed
- A path that is the home itself is left alone when a tool's own home volume is made from the shared home of an earlier version (#58). For a tool whose configuration file sits directly in `/home/dev`, the copy ended on that path in a refused `mkdir`, and the launcher said the tool's state was not copied, though everything else of the tool's was; a path the old home has not got is not a failure either now. No built-in tool has such a path. The launcher in Go has left it alone from its first cut.

## [0.3.0] — 2026-12-15

### Added
- Amp as a built-in tool (#3): from its lockfile, without install scripts, the command linked to the platform package's binary; on Linux arm64 and x64. `avs login amp` runs `amp login`, which prints its own page and takes the code the page shows back, or listens for the page's callback on one of ten ports, published for the sign-in. The sign-in was not tried end to end: that needs an account. `avs exec amp "…"` runs `amp -x --dangerously-allow-all`: in execute mode Amp holds back any command outside its allowlist for an approval that nobody can give, and the container is the fence.
- Goose as a built-in tool (#3): from its lockfile, without install scripts — its packages have none — the command linked to the platform package's binary; on Linux arm64 and x64. Its secrets go to a file in its home, as there is no keyring daemon in the container, and its telemetry is off. `avs login goose` runs `goose configure`, where the provider and its key are entered; the sign-in through OpenRouter listens for its callback on port 3000, published for the sign-in, and providers whose sign-in picks a port of its own cannot receive theirs here. Not tried end to end: that needs an account.

### Changed
- The tag of a tool's image is the same wherever the checkout is. It was the fingerprint of the tool's files under their absolute paths, so a second clone, or one that moved, built every tool image again for the same bytes. Every tool's tag changes once, as the tunnel's did; the images are rebuilt from cached layers (#52).
- A bare `avs` still starts Claude Code. The fallback was "the first built-in by name", and Amp sorts before Claude Code; it is named now.
- The `tool` stage of `test/ci.sh` takes the tools to run as `AVS_CI_TOOLS`, a comma-separated list — `codex` by default.

### Fixed
- The tunnel image is named by everything it is built from. Its tag was the fingerprint of three files — the Dockerfile, the entrypoint and the egress check — while the image is also built from the wrapper that picks the iptables backend and from the two lists of the kinds of outbound and endpoint, so a change to one of those three alone left every computer with the old tunnel image. The tag changes once for everyone; the image is rebuilt from cached layers in seconds. `test/lint.sh` now holds the list of each image against the COPY lines of its Dockerfile, and refuses a tool whose Dockerfile copies from outside its own directory, so that the next file copied in is not left out (#41).
- A tool's definition no longer inherits the tool loaded before it. `tool_load` read the file over the fields that were still set, so a field the file leaves out — as the example of a tool the user brings leaves out its sign-in, having none — was the other tool's: its sign-in command, its page, the files of its account. Only `avs tools list` loads more than one tool in a run, and it reads the two fields every tool sets, so nothing was affected yet; with one home volume per tool it was one new command away from copying another tool's account into a new volume, as that copy takes what `TOOL_STATE` names. A definition is read now as if it were the only one, and `test/launcher.sh` checks it (#42).
- `avs down` takes the sandbox down from a person's shell. compose.yaml asks for the exit's address and the profile's file for every command, taking everything down included, and `down` was the one command that did not load the profile first: from a shell without those values it printed "The sandbox is down" and left the tunnel and every session running, the error of compose swallowed after it. A stop does not depend on the profile being readable any more: compose gets stand-ins where the real values are not in the environment, the containers of the project are removed by their label whatever compose could parse, and the sandbox is called down only once none is left. The tests export those values to every launcher they start, which is why none of them saw it; the new check runs `down` as a person does (#48).
- `avs status` and `avs doctor` name the tunnel's last exit check over a healthy tunnel, and a tunnel that does not come up is explained. What the `docker inspect` template prints of the health log ends with an empty line, and the last line taken as it is was empty: the line read "last exit check:" and nothing after it, and `tunnel_reason` said "no entries" with entries there — so none of its hints could ever match. The empty lines are dropped before the last is taken (#54).
- `avs upgrade` on a Mac no longer removes the tunnel image it has just rebuilt, and `avs doctor` counts the images of earlier inputs as it does on Linux. The launcher chose the images to keep with a basic regular expression that alternates (`\|`), a GNU extension: the BSD grep of macOS read it as one pattern with bars in it, and the lines it was meant to drop went through — after an upgrade on a Mac, `avs status` said the images were not built until the next session built the tunnel again. One pattern per `-e` now, which every grep alternates; `test/lint.sh` refuses the next one (#50).

### Security
- Claude Code's own command sandbox can be enabled in its image (#44). It needs `socat` beside bubblewrap, for the bridges through which a sandboxed command reaches its allowed domains, and the image did not have it: with the sandbox enabled in the settings, the commands ran unsandboxed, and only `claude sandbox status` said so. The image has it now. `test/tools/claude.sh`, run by `avs verify claude` and by the e2e's stage `claude-sandbox` (`test/sandbox.sh`), checks that the sandbox is enabled and nothing is missing — on the image of v0.2.0 it fails, naming `socat`. Whether a sandboxed command writes inside the workspace and not outside it still needs a session, so an account (#11): Claude Code has no command that runs one command under its sandbox.

## [0.2.0] — 2026-12-02

### Added
- The resolver is the profile's to choose (#8): `dns` names the DNS-over-HTTPS server — its address, a name for TLS, a port, a path — and the rule-sets whose names get no answer at all. Without it, names are resolved at `1.1.1.1` as before. A hostname is pinned to an address when the profile is stored, as the server is, and kept as the name for TLS.
- OpenCode as a built-in tool, brought in by @samriddhi34 in #18: from its lockfile, without install scripts, the command linked to the platform package's binary; on Linux arm64 and x64.
- A test that starts the launcher from a terminal, as a person does — every other test runs it without one — and tests of a link to the launcher, of `install.sh` beside such a link, and of what a refused `profile set` leaves in the temporary directory (#27).

### Changed
- The example of a tool the user brings is Qwen Code: OpenCode became a built-in, and the four READMEs and `docs/tools.md` point at the new example; the translated READMEs have OpenCode's row.
- The e2e is shorter and says where its minutes go. The interval of the tunnel's healthcheck (`AVS_HEALTH_INTERVAL`) and the age after which a tunnel without sessions is replaced (`AVS_STALE_AFTER`) can be shortened by a test; the defaults are as before, 30 s and 120 s. Seven of the e2e's ten minutes were `test/launcher.sh` waiting on them (#29).
- In CI the e2e is two jobs in parallel, `e2e` and `e2e: launcher`, each against a peer of its own; `test/ci.sh` takes `--only` and `--skip` with the names of its stages (#29). `test/lint.sh` runs actionlint over the workflows as well: a workflow that does not parse keeps every job of a run from starting, the lint job's own step included.

### Security
- One home volume per tool (`avs-home-<tool>`): a session of one tool can no longer read another tool's token, configuration or history (#10). On a computer that has the shared volume of an earlier version, each tool's own volume starts as a copy of what was the tool's in it — its state and its configuration, nothing of another tool's. The old volume stays as it is, and `avs status` and `avs doctor` say so until it is removed. Anything else the shared volume held — an SSH key, a token for a registry — is not copied: put it into the home of the tool that needs it. `docker compose run <tool>` by hand names the home from now on: `AVS_HOME_VOLUME=avs-home-claude docker compose run claude`.

### Fixed
- A session or a sign-in started from a terminal: the launcher stopped at once with `tty[@]: unbound variable` on macOS, whose `/bin/bash` is 3.2 and treats an empty array as unset. None of the tests saw it, as they run the launcher without a terminal; the lint now refuses an array that is emptied somewhere and expanded without the guard.
- A tool the user brings is built on its first run, as the docs say, and `avs upgrade` rebuilds: compose asks for the exit's address and the profile's file even to build, and both built before the profile was loaded. The tests export those values to the launcher, which is why none of them saw it; the test of the first run withholds them now.
- A tool's own arguments reach it: `avs codex --version`, `avs claude --resume` and any other first argument stopped at the image's entrypoint, because a command given to `docker compose run` replaces the image's `CMD`, where the tool's name was. The launcher names the tool itself.
- `avs exec <tool> "…"` runs: it stopped with `TOOL_EXEC: unbound variable`, as the tool's definition was never loaded before its command was built. Both were found by the test of a tool the user brings, which runs the launcher as a person does, without the variables the other tests export for it.
- A link to the launcher in a bin directory runs, and `install.sh` refuses to write its shim over one (#26). The checkout was looked for beside the link, not beside the launcher; and a shim written through the link replaced the launcher itself with two lines.
- `AVS_ALLOW_VPN=1` is honoured by `avs verify`: it read a variable of another name, so the documented override did nothing.
- The exit profile, an import and a tool's configuration in transit live in the launcher's private directory, which the exit trap removes whatever happens. They were single files in the temporary directory, which nothing removed when the command was interrupted or refused — the profile, with the server's credentials, among them.
- A host without `shasum` names the tool images by their real fingerprint. The tags of the tools were computed through `shasum` alone and came out empty there, so a changed lockfile could reuse an old image.
- `entrypoint.sh --check` removes the copy of the profile it made: a second exit trap had dropped it from the cleanup.

## [0.1.0] — 2026-11-30

### Added
- The sandbox: a tunnel service (sing-box with a TUN, a firewall rule that leaves the interface to sing-box alone, through whichever backend of iptables the host's kernel answers) and one container per tool in its network namespace, with no capabilities, a read-only root, a ceiling on processes and memory.
- The exit check from the outside, as the tunnel's healthcheck and again before any tool starts; `avs verify` with the storm of attempts to leave, judged by what the outside world answers.
- Any sing-box outbound or WireGuard endpoint as the exit, from a profile in the Keychain or a file; nine example profiles; hostnames pinned to addresses when the profile is stored.
- Claude Code, Codex CLI, Gemini CLI and GitHub Copilot CLI as built-in tools, each installed from a lockfile without install scripts; any other CLI from a small definition file (`avs tools add`).
- The sign-in through the tunnel's own proxy, with a temporary browser profile forced through it and a leak test page first.
- The life of the tunnel: never recreated under a running session, reaped after a crash, gone with the last session or kept warm for a while.
- Carrying the profile and a tool's account to another computer, encrypted with a passphrase; a tool's configuration opened from the host; heavy project directories on volumes.
- Continuous integration: shellcheck at its strictest, the public audit, every image built, every example profile checked, and an end-to-end run against a WireGuard peer created for the test.
- The README in English, Russian, Chinese and Spanish; the design, the threat model, profiles and tools documented.

[unreleased]: https://github.com/abdulovia/agent-vpn-sandbox/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/abdulovia/agent-vpn-sandbox/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/abdulovia/agent-vpn-sandbox/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/abdulovia/agent-vpn-sandbox/releases/tag/v0.1.0
