# Threat model

What agent-vpn-sandbox protects, against whom, and what it does not.

## The assets

1. **The real address of the computer.** The address the agent's traffic would leave from without the tunnel.
2. **The rest of the computer.** Everything outside the project directory: other projects, documents, the Keychain, the Docker socket.
3. **The computer's stability.** A runaway agent should not take the host down.

## The adversary

The agent's process, running code that the user did not write and did not review: a shell command from a prompt injection, a dependency's install script, a tool the agent called with the wrong arguments. It runs as the user, inside the tool container, with the tool's own privileges there — and nothing more.

Not in scope: a kernel or container-runtime escape (a vulnerability in Docker, in the VM, or in Linux itself); the exit server, which is the user's own and is trusted by construction; the host's other software.

## The properties, and what enforces them

| Property | Enforced by | Verified by |
|---|---|---|
| The agent's traffic leaves only through the exit server | one network namespace; the TUN claims every packet; the firewall rule lets only sing-box use `eth0` | the storm's 31 attempts, each judged by what the outside world answers |
| There is no fallback to the real address | there is no direct path to fall back to; a dead tunnel means no network | the failures test: exit server dropped, sing-box paused, sing-box killed, tunnel restarted — never a direct connection |
| DNS does not leak | port 53 hijacked at the TUN; DoH through the tunnel; the tool's resolver is `1.1.1.1` | the storm: a query to a TEST-NET address is answered (so every port-53 packet is captured), and the resolver path forwards no client subnet
| The agent sees only the project and its own home | read-only root; the project bind; one volume; nothing else mounted | the launcher test: the root filesystem is read-only; the sandbox checks: writes outside the workspace fail where the tool has its own sandbox |
| The agent cannot gain privileges | no capabilities, `no-new-privileges`, the seccomp profile, an unprivileged user namespace for the tool's own sandbox. The tool containers run without Docker's default AppArmor profile, which would deny that sandbox's mounts; what it would add on top of the above is narrow | the storm: raw sockets, `SO_MARK`, routes, sysctls, `/dev/net/tun` are all refused |
| A runaway agent cannot exhaust the host | `pids_limit`, `mem_limit`; the tunnel's `oom_score_adj` is lowered so the kernel kills the agent first | the launcher test: the limits are in place |

The exit address itself is checked by the outside world (`egress-check.sh`), twice: as the tunnel's healthcheck, and in each tool container before the tool starts.

## What it does not protect against

- **The content of the traffic.** The sandbox controls *where from* and *where to*, not *what*. An agent that wants to send the project's files somewhere can do so through the tunnel as through any network. The exit server sees the traffic's metadata, as any VPN server does.
- **The agent's work on the project.** It can read and write the project directory; that is its job. Use git.
- **The agent's own credentials.** The tool's account token is in the home volume, readable by the agent's process, because the tool needs it. It is not in any other tool's: each tool has a home volume of its own (`avs-home-<tool>`), so a session of one tool cannot read another's token.
- **A tool's own bugs.** A coding agent that deletes the wrong file inside the project has not escaped anything.
- **Traffic analysis.** The traffic to the exit server is what it is: a tunnel. Nothing here makes it look like something else.
- **The exit server's operator.** The traffic leaves from the server, in the clear to its destination; the operator of the server can see where it goes.
- **Sleep, wake, reboot.** The storm and the failures test cover a tunnel that stops; what the computer's own sleep does to it is tested separately (`test/sleep-wake.sh`), with a person.

## Deliberately not done

- Making the traffic look like residential traffic, or like anything else, for the antifraud systems of a provider. The project changes the source address of the agent's traffic and says so; what a provider makes of that is between the user and the provider.
- Rules about what the agent may say or do with a provider's account. Those belong to the tool and to the user.

## How the properties are re-verified

`avs verify` on the user's own machine, with the user's own server: the firewall, the tool's own sandbox, the storm. The same storm and the failures test run in CI against a WireGuard peer created for the test, where the echo server answers the client's address before NAT, so a leak would show an address other than the tunnel's. Any new way out of the namespace belongs in `test/storm.py` next to the others.
