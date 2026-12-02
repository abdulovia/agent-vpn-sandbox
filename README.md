# agent-vpn-sandbox

**Run AI coding agents — Claude Code, Codex CLI, Gemini CLI, GitHub Copilot CLI, OpenCode, Amp, Goose, or any other CLI — in a Docker sandbox whose only way out is your own VPN server.** Fail-closed: if the tunnel is down, the sandbox has no network, and nothing falls back to your real IP address — an IP leak has no path here.

[![ci](https://github.com/abdulovia/agent-vpn-sandbox/actions/workflows/ci.yml/badge.svg)](https://github.com/abdulovia/agent-vpn-sandbox/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/abdulovia/agent-vpn-sandbox)](https://github.com/abdulovia/agent-vpn-sandbox/releases)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

English | [Русский](README.ru.md) | [简体中文](README.zh-CN.md) | [Español](README.es.md)

## Why

A coding agent runs commands you did not write and talks to services you did not choose. Two things follow: it should not see more of your computer than the project needs, and the network it uses should be one you control.

A VPN switched on for the whole computer is a setting that gets switched off, or one that leaks while it reconnects. Here the exit is a property of the sandbox, not of the computer:

- **One exit, by construction.** The agent's container has no egress of its own. It shares a namespace with a sing-box tunnel, and a firewall rule in that namespace lets nothing reach the network card except sing-box itself. Routing alone would not do: an unprivileged process can bind a socket to the interface and leave directly. The rule stops that.
- **Verified from the outside.** Every 30 seconds, and again before any tool starts, echo services are asked which address they see. Two must name your server's address and none may name another. Otherwise the sandbox stays without network — the check never prints the wrong address, since that one could be yours.
- **DNS goes the same way.** Every port-53 packet is captured and resolved over DoH through the tunnel. No resolver of the host: no DNS leak.
- **The agent's own sandbox keeps working.** Codex CLI and Claude Code sandbox their commands with bubblewrap; the container's seccomp profile allows the user namespaces that needs. You get both fences.
- **Nothing else of the computer.** No capabilities, a read-only root filesystem, a ceiling on processes and memory, the project mounted at its own path, and a home volume of each tool's own. No Docker socket, no Keychain, no other directories.

## How it works

```
 your computer                          one Docker network namespace
 ┌──────────────────────────────┐      ┌───────────────────────────────────────┐
 │ agent-vpn-sandbox (launcher) │      │ tunnel: sing-box, TUN, firewall        │
 │   avs claude "fix the tests" │      │   firewall: only sing-box sends from   │
 │                     ───────────────▶│   eth0 · DNS over DoH via the tunnel   │
 │                              │      ├───────────────────────────────────────┤
 │   images tagged by the hash  │      │ claude · codex · gemini · copilot      │
 │   of their inputs; profile in │      │   no capabilities · read-only root     │
 │   the Keychain (or a file)   │      │   seccomp · pids and memory limits     │
 └──────────────────────────────┘      └───────────────────┬───────────────────┘
                                                           │ the outbound of your profile
                                                           ▼
                                              your VPN server  ──▶  the internet
                                     WireGuard, VLESS, Shadowsocks, Trojan, Hysteria2, …
```

The launcher starts the tunnel, waits until the exit is confirmed, then runs the tool as a one-off container in that namespace. The tunnel is never recreated under a running session. When the last session ends, the tunnel goes away, so nothing of the sandbox keeps running. [docs/design.md](docs/design.md) has the details; [docs/threat-model.md](docs/threat-model.md) says what it does and does not protect against.

## Requirements

- Docker with Compose v2: Docker Desktop on macOS (Apple Silicon and Intel) or Linux, Docker Engine on Linux, or Docker Desktop's WSL2 integration.
- `jq` and `curl` on the host; `git` for the identity the agent's commits carry.
- A VPN or proxy server of your own, and its public address. Anything sing-box speaks: WireGuard, Shadowsocks, VLESS (with REALITY), Trojan, VMess, Hysteria2, TUIC, SSH, AnyTLS, Tor, or a SOCKS/HTTP proxy.

## Quick start

```sh
git clone https://github.com/abdulovia/agent-vpn-sandbox.git
cd agent-vpn-sandbox
./install.sh                       # or: PREFIX="$HOME/.local" ./install.sh

avs doctor                         # Docker, jq, the profile, the images: what is missing
avs profile set < exit.json        # the profile, below
avs setup                           # build the images, then verify the sandbox
avs login claude                    # the browser step goes through the tunnel's own proxy
cd ~/code/my-project && avs claude  # the project is the current directory
```

`avs` is the short name of `agent-vpn-sandbox`. The first `avs setup` builds the images: a few minutes.

### The profile

The exit address the outside world must see, and how to reach the server:

```json
{
  "exit": { "ipv4": "203.0.113.10" },
  "endpoint": {
    "type": "wireguard",
    "address": ["10.8.0.2/32"],
    "private_key": "<your key>",
    "peers": [{ "address": "203.0.113.10", "port": 51820, "public_key": "<the server's key>", "allowed_ips": ["0.0.0.0/0"] }]
  }
}
```

For every other protocol the second part is `"outbound"` with a sing-box outbound of that kind: [examples/profiles/](examples/profiles/) has one per protocol, and [docs/profiles.md](docs/profiles.md) explains the fields. A hostname is resolved once, when the profile is stored, and pinned to an address. The profile lives in the Keychain on a Mac and in `~/.config/avs/profile` elsewhere, never in the repository.

## Tools

| Tool | Run | Unattended | Sign in | Its own command sandbox inside |
|---|---|---|---|---|
| Claude Code | `avs claude` | `avs exec claude "…"` | `avs login claude`: a long-lived token; its URL goes into the proxied browser | bubblewrap: works; `avs verify claude` checks that it can be enabled |
| Codex CLI | `avs codex` | `avs exec codex "…"` | `avs login codex`: a device code | bubblewrap: works, checked by effects |
| Gemini CLI | `avs gemini` | `avs exec gemini "…"` | an API key in `~/.gemini/.env`, or a Google account | needs Docker or Podman of its own: the container is the fence |
| GitHub Copilot CLI | `avs copilot` | `avs exec copilot "…"` | `avs login copilot`: a device code | — |
| OpenCode | `avs opencode` | `avs exec opencode "…"` | `avs login opencode` | — |
| Amp | `avs amp` | `avs exec amp "…"` | `avs login amp`: it prints its page and takes the code the page shows back; the page goes into the proxied browser | — |
| Goose | `avs goose` | `avs exec goose "…"` | `avs login goose`: the provider and its key are entered in its own prompt; a provider's sign-in page goes into the proxied browser by hand | — |

Any other CLI is one small file away: [`avs tools add`](examples/tools/qwen-code.sh). The built-in ones are installed from lockfiles without install scripts; [docs/tools.md](docs/tools.md) lists the fields and the trade-offs of each.

The tool a bare `avs` starts is `AVS_TOOL` in `avs.env`, else Claude Code.

## Exit servers

| Protocol | Where the server is | Example |
|---|---|---|
| WireGuard | `endpoint` | [wireguard.json](examples/profiles/wireguard.json) |
| Shadowsocks | `outbound` | [shadowsocks.json](examples/profiles/shadowsocks.json) |
| VLESS + REALITY | `outbound` | [vless-reality.json](examples/profiles/vless-reality.json) |
| Trojan | `outbound` | [trojan.json](examples/profiles/trojan.json) |
| VMess | `outbound` | [vmess.json](examples/profiles/vmess.json) |
| Hysteria2 | `outbound` | [hysteria2.json](examples/profiles/hysteria2.json) |
| TUIC | `outbound` | [tuic.json](examples/profiles/tuic.json) |
| SSH | `outbound` | [ssh.json](examples/profiles/ssh.json) |
| AnyTLS | `outbound` | [anytls.json](examples/profiles/anytls.json) |

A SOCKS or HTTP proxy works too, with the caveat that the link to it is whatever the proxy gives: prefer a kind that encrypts. `direct`, `block`, `selector` and `urltest` are refused: the exit has to be one server, so that one address can be verified. Exits that rotate their address are not supported yet.

## Commands

```
avs [TOOL] [args…]        run a tool here; the project is the current directory
avs run TOOL [args…]      the same, explicit
avs exec TOOL "prompt"    one prompt in, the answer out
avs shell [-c CMD]        an ordinary shell inside the sandbox, in this directory
avs login [TOOL]          sign in inside the sandbox; the browser step goes through its tunnel
avs tools                 the tools of this checkout;  tools info TOOL;  tools add FILE;  tools remove TOOL
avs profile set|export|import         the exit profile (Keychain, or AVS_PROFILE_JSON)
avs auth TOOL export|import          a tool's account, encrypted with a passphrase
avs config TOOL show|edit|path       the tool's configuration file, in the home volume
avs volume add DIR | list | remove DIR   a heavy directory of the project, kept on a volume
avs status | verify | doctor | logs [--debug] | setup | upgrade | down | uninstall
```

Settings go in `avs.env` next to the launcher; every value has a default ([avs.env.example](avs.env.example)): the profile's location, the default tool, an idle timeout for the tunnel, the limits of the container, the port of the sign-in proxy.

## What `verify` proves

`avs verify` is the reason to trust the sandbox on *your* machine, with *your* server:

1. **The firewall** is in place in the tunnel's namespace.
2. **The tool's own sandbox** works — where the tool has one: a sandboxed command writes inside the workspace, not outside it, and reaches the network only through the exit.
3. **The storm**: an unprivileged process tries every way out it has — sockets bound to the interface, `SO_BINDTODEVICE`, IPv6, UDP and STUN, ICMP, DNS to other resolvers, raw sockets, routes and sysctls, a namespace of its own — and each attempt is judged by what the outside world answers. None may show an address other than the exit's.

It refuses to run while the computer itself leaves through the same server (a VPN to it switched on): with that, the exit check could not tell the tunnel from the computer's own connection, and a green report would mean nothing.

## Platforms

- **macOS**: Docker Desktop; developed and verified on Apple Silicon. The images are built for Intel too.
- **Linux**: Docker Engine; no Keychain, so the profile is a file. The firewall rule goes through whichever backend of iptables the host's kernel answers, legacy or nftables; the kernel modules it needs (`xt_owner`, `xt_conntrack`) are what any Docker host has, or `modprobe` loads them. The whole test suite, including an end-to-end run against a WireGuard peer created for the test ([test/ci.sh](test/ci.sh)), runs in CI on Ubuntu.
- **Windows**: through WSL2 and Docker Desktop's integration, as Linux. Not tested yet: reports welcome.

## FAQ

**Does it hide my IP address from the AI provider?**
Everything the agent's process sends leaves from your server's address — the provider, and every other service the agent talks to, sees that one. The server's operator, in turn, sees the traffic. What it does not do is make the traffic look like anything else, or change how the account behaves.

**Is this a VPN?**
No. It is a sandbox with a mandatory exit. The VPN or proxy server is yours to have: this project brings the fence around the agent and the proof that the fence holds.

**Why not just switch on a VPN?**
Because it is a switch. It can be off, it can drop and reconnect while applications keep sending, and it covers everything on the computer alike. Here, "off" means the sandbox has no network at all.

**What happens when the tunnel dies?**
The sandbox loses its network and stays that way; nothing is rerouted. A session that is running keeps running, and a notification says the exit is gone. A new session waits for the tunnel to recover, and refuses if it does not.

**Can I use a commercial VPN?**
If it gives you a configuration sing-box speaks and a fixed address you know, yes. A service that rotates its exit address cannot be verified and is not supported yet.

**Does the agent's own sandbox still work?**
For Codex CLI and Claude Code, yes: both use bubblewrap, and the seccomp profile allows what it needs. Gemini CLI's optional sandbox needs Docker or Podman of its own, which a container cannot have; inside agent-vpn-sandbox the container is the fence.

**What of my computer can the agent reach?**
The project directory, mounted at the same path it has on the host, and the tool's own home volume with its state. Nothing else: no other directories, no Docker socket, no Keychain. The agent's own permissions still apply on top of that.

**Does it work with an IDE's agent extension?**
Not in this version: the extension runs outside the sandbox. The CLI inside it is the supported way; [the roadmap](https://github.com/abdulovia/agent-vpn-sandbox/milestones) tracks the rest.

**Is it allowed by the providers?**
That is between you and them; read their terms. This project changes nothing about the account, only where the traffic leaves from.

## Alternatives

[gluetun](https://github.com/passteque/gluetun) puts a VPN client in a container for other containers to use; [vpnonly](https://github.com/kanishkdan/vpnonly) routes chosen apps through WireGuard on macOS; [jailoc](https://github.com/seznam/jailoc) runs agents in microVMs with egress rules; [locklane](https://github.com/leoaic0nt3nt/locklane) is Claude Code with a VPN kill switch. agent-vpn-sandbox differs in being built around one verified exit for any CLI: the firewall rule, the exit check from the outside, and the sign-in through the tunnel's own proxy.

## Contributors

The project is built by the people whose changes are in it, and the first from outside came the day after the release: [@samriddhi34](https://github.com/samriddhi34) brought OpenCode in as a built-in ([#18](https://github.com/abdulovia/agent-vpn-sandbox/pull/18)). The [contributors' list](https://github.com/abdulovia/agent-vpn-sandbox/graphs/contributors) is kept by GitHub; a merged pull request puts you on it. Regulars are invited in as collaborators, with a say over issues and pull requests.

## Roadmap and contributing

The [milestones](https://github.com/abdulovia/agent-vpn-sandbox/milestones) hold what is planned; issues labelled [`good first issue`](https://github.com/abdulovia/agent-vpn-sandbox/labels/good%20first%20issue) are a good place to start. [CONTRIBUTING.md](CONTRIBUTING.md) has the development setup and the tests. Security issues: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
