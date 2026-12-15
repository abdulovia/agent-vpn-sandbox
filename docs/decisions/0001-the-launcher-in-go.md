# 1. The launcher in Go

Accepted on 2 December 2026, after the RFC (#30). The steps that follow are issues: #31 (this record, the freeze, a skeleton), #32 (parity), #33 (the tests in Go), #34 (releases), #35 (Docker through its API).

## Context

The launcher is 1.5k lines of bash 3.2 in nine modules, so that a Mac needs nothing but Docker, `jq` and `curl`. The images are 350 lines of POSIX sh: the tunnel's entry point and its `iptables` wrapper, the egress check, the base image's gate. The tests are 1.5k lines of bash and 0.7k of Python.

The design is right and is not in question: a tunnel container that owns the network namespace with a firewall rule, tool containers that join it, the exit verified from the outside before anything starts. The question was the language of the control plane — the launcher and the tests — and the project's own log answered it. Each of these was a real defect here, and each exists only because the control plane is shell:

- bash 3.2 treats an empty array as unset: `tty[@]: unbound variable` on the first session started from a terminal on a Mac (#19), after 23 of 23 tests had passed.
- `shasum` is not everywhere: on a Linux host without Perl every tool tag came out empty and a stale image was reused (#28).
- Links: `ROOT` was taken from the path the link had, not the launcher's (#26).
- A terminal for a test: `script` takes arguments on a Mac and a string for `-c` on util-linux (#27).
- A helper that sets a variable, called inside `$(…)`, sets it in a subshell: the private directory was left behind, and only a new test saw it (#28).
- `TMPDIR` is unset on a Linux runner; `sha256sum` here, `shasum` there; the backend of `iptables` differs by host; `grep` differs; `date` differs.
- The profile is JSON, read through `jq` and `grep` in pipelines: a typo is found at run time, by a test that needs Docker and seven minutes.
- The lint has grown its own checks — the array guard, the names of helpers — to catch what a compiler would not have let be written.

The features on the roadmap each pay this again: a resolver of the profile's own (#8), exits that rotate their address (#2), Windows without WSL (#5), a Homebrew tap (#6), a one-line installer (#15).

## Options

**A. Stay in shell, harden it.** shellcheck at its strictest, the tests as they are. Every item above stays possible; each new command is another place for bash 3.2, BSD and Linux to disagree.

**B. Go for the launcher, and the tests in Go too.** One static binary per OS and architecture: no bash of a particular version, no `jq`, `curl` or `shasum` on the host; macOS on Intel and Apple silicon, Linux, Windows without WSL or PowerShell (#5). The language of what we orchestrate — Docker, Compose, sing-box and the WireGuard tooling are Go — with the libraries for a typed profile, errors as values, a real terminal, and the Docker API. Tests: the pure parts as unit tests in milliseconds; the end-to-end ones as `go test`, sharded and parallel in CI (#29). Releases built by one workflow — checksums, an SBOM, a signature — and the tap (#6) and the installer (#15) as a download of a file.

**C. Rust.** The strongest guarantees, and the highest wall for the contributors a day-old project wants: a slower toolchain, fewer of Docker's libraries to lean on. Not for the launcher now; the right choice later for a piece that needs it.

**D. TypeScript (Node, Bun, Deno).** Close to the CLIs we sandbox, and it compiles to a binary — but the binaries are 50–100 MB, the runtime brings its own release cadence, and ptys, process groups and file descriptors are where it is weakest. Not for a tool whose job is to keep a process from reaching a network.

**On microservices.** A local launcher is the one place they do not belong: every extra daemon on the host is another process that can reach the network outside the tunnel, which is the thing this project exists to prevent. The boundaries that matter are the container, its network namespace and the firewall rule. Languages already combine here — inside the images, where each CLI brings what it needs, and in the tunnel image, where sing-box is a Go binary.

## Decision

**B.** One compiled program for the control plane — the launcher, then the tests — and the images stay as they are: their entry points are short, they run where there is no Go toolchain, and nothing above faults them. No service on the host. The migration goes by strangler, not by rewrite:

1. This record, the freeze, and a skeleton with the same contract (#31).
2. Parity: the new launcher runs `test/launcher.sh`, `test/tool.sh` and `test/ci.sh` unchanged (#32).
3. The tests in Go (#33).
4. Docker through its API (#35).
5. Releases: one binary per OS and architecture, checksums, an SBOM, a signature (#34).
6. v1.0: the shell launcher moves to `legacy/` for one release, then goes.

What the decision means from this merge on:

- **The shell launcher takes fixes only.** `agent-vpn-sandbox` and `lib/` get defects corrected, and nothing new: the features of v0.2.0 are written once, in Go. The images, the tools and their entry points are not frozen — they are not the launcher.
- **The tests are the referee, not the port's author.** The shell launcher stays as the reference until the new one has passed every check it passes.
- **The Go source holds no shell.** The launcher is a program, not a wrapper over the shell one. No `sh -c` or `bash -c` on the host — a binary that needs a bash has moved nothing, and Windows has one only with Git Bash or WSL — and no shell program as a string literal, which no compiler, no test and no lint sees. What must run in a container goes as arguments to a program of the image (`cat`, `cp`, `test`), or is a script the image ships, as `tunnel/avs-iptables` and `shared/egress-check.sh` are. The one exception is a tool's own command — the test of its definition, its sign-in — which the launcher sends to the shell of the tool's image, because the definition says so and the images stay POSIX sh; the line that does it says why, and `test/lint.sh` refuses every other `sh`, `bash` or `-c` in `cmd/` and `internal/`. The tests are not under this rule: they run the shell launcher as the reference.
- **A definition is read, not run.** `tool.sh` stays the one file both launchers read, and it is a list of literal assignments: the Go launcher parses it, the shell one sources it, and a test holds the two readers together, bash being the reference.
- **Byte for byte only where it already is.** `test/parity.sh` holds `status`, `doctor` and `down`. For everything that comes next the shell launcher's tests are the bar, and the Go launcher's output may be better where no test pins it: a quirk of the shell's is not a contract.
- **One repository, one module.** The Go module is at the root of the checkout, `cmd/avs-go` and `internal/launcher`, built by CI for linux, darwin and windows on amd64 and arm64 from its first commit. It depends on nothing outside the standard library until a step needs it.
- **The same contract.** Both launchers run against the same files and name things the same way: the compose files, the `AVS_*` variables and `avs.env`, the profile's format and its homes (the Keychain on a Mac, a file of mode 600 elsewhere, `AVS_PROFILE_JSON`), the compose project `avs`, the container `avs-tunnel`, the home volumes, and the tags of the images — the same fingerprints, so the same images serve both.
- **The binary is `avs-go` until it takes the shell launcher's place.** The name `avs` belongs to the shim `install.sh` puts on the path, and to what a person runs today.

## The first cut

The skeleton of #31 was written for output identical to the shell launcher's, and it took the shell's mechanisms along with the shell's contract: `bash -c` with `eval` on the host to read a definition, `sh -c` snippets inside containers, `curl` for the host's own address. It passed its tests, and it was the shell launcher in another syntax — a binary that still needed a bash on the host, which is what the move was to do away with. The three rules above come from it, written before any more was.

## Consequences

What it costs:

- **A binary is harder to read than 1.5k lines of shell.** Kept honest by reproducible builds, a published SBOM and signature (step 5), and a source that stays small enough to read in a sitting.
- **Contributors who know shell and not Go.** Good first issues from the skeleton on; the Go stays idiomatic and small, as the shell is; the shell launcher is there to read beside it for as long as both live.
- **Two launchers to keep in step, for a while.** `test/parity.sh` holds the output of the one against the other's for `status`, `doctor` and `down`, and the shell launcher's tests are the bar for the rest; a contract that drifts is a defect of the port.
- **A toolchain in CI.** `setup-go`, pinned by commit as the other actions; the build of the module is seconds beside the images' minutes.

What it buys:

- No bash 3.2, no BSD and Linux to reconcile, no `jq`, `curl` or `shasum` on the host; Windows without WSL on the way.
- A profile that is a type, validated by a function with tests that run in milliseconds; errors that are values.
- Tests that run in parallel and in shards, and a release that is a download.

What it must not lose:

- **"You can read it all."** The launcher's map in the README covers the Go too.
- **The checks that found the shell's bugs.** They would find a port's bugs too: they run against both launchers until the shell one goes.
- **The user who runs a script from a clone today.** The clone keeps working until v1.0; the binary is an addition first.
