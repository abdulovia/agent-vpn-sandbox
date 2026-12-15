# How it works

The short version is in the README. This is the long one: what each piece does, and why it is the way it is.

## The pieces

| Piece | What it is |
|---|---|
| `agent-vpn-sandbox` | the launcher: a bash script and nine modules in `lib/`. Runs on the host. |
| `cmd/avs-go`, `internal/launcher/` | the launcher in Go, beside the shell one: `status`, `doctor` and `down`, with the shell launcher's output from the same files (`test/parity.sh` holds the two equal), and a session — `run`, `exec`, `shell` — through the tunnel's life as the shell launcher keeps it ([the decision](decisions/0001-the-launcher-in-go.md)). |
| `compose.yaml` | two services in one network namespace: `tunnel`, and one per tool. |
| `tunnel/` | the tunnel image: Alpine, sing-box, iptables. |
| `base/` | the base image every tool is built from: Debian with the toolchains an agent needs, and the entrypoint with the gate. |
| `tools/<id>/` | one image per built-in tool: a lockfile, a Dockerfile, and `tool.sh`, what the launcher needs to know about the tool. |
| `tools.d/<id>.sh` | a tool the user added with `avs tools add`. |
| the profile | the exit address and the sing-box outbound or endpoint that reaches it. In the Keychain on a Mac, in `~/.config/avs/profile` elsewhere. |

## One network namespace, two services

`docker compose` starts the `tunnel` service with `network_mode: bridge`, so it owns a network namespace of its own. Every tool service has `network_mode: service:tunnel`: it joins that namespace and has no interface of its own. What the tool sends goes out through the tunnel's `tun0`, `eth0`, and loopback — nothing else.

sing-box, started by `tunnel/entrypoint.sh`, creates a TUN with `auto_route` and `strict_route`: every packet that no route claims goes into `tun0`, ICMP included. Inside sing-box it becomes a connection of the outbound in the profile, and leaves through `eth0` to the exit server.

### Why routing is not enough

An unprivileged process can open a socket, bind it to `eth0`'s address, or with `SO_BINDTODEVICE` to the interface itself, and send directly — the routing table is consulted only for sockets that are not bound. This was measured: the first version, routing alone, let a plain `curl --interface eth0` reach an echo service, which reported the host's own address.

So the entrypoint installs one rule in the namespace's `OUTPUT` chain, for IPv4 and IPv6, before anything else starts:

```
-o eth0 -m owner ! --uid-owner 590 -m conntrack --ctstate NEW -j DROP
```

sing-box runs as uid 590. Everything else that tries to start a connection on `eth0` is dropped. If the rule cannot be installed, the entrypoint exits and the tunnel never comes up.

**Which iptables.** The rule goes in through `avs-iptables`, a small wrapper in the image: it tries the legacy backend of iptables, then the nftables one, and stays with the one the host's kernel answers. A Linux whose Docker speaks nftables has the latter loaded and not the former; Docker Desktop has both built in. And a container cannot load the kernel's modules itself: the autoload request reaches the container's own `modprobe`, which has none — which is what a Linux runner taught the first end-to-end run. When neither backend answers, the tunnel says so and does not start. The launcher's firewall check and the tests ask through the same wrapper, so they always look at the table the rule is in. The modules the rule needs, `xt_owner` and `xt_conntrack`, are the one thing a Linux host must have loaded or loadable: a host where Docker's own rules run has them, or `modprobe` loads them.

Only *new* flows are judged. Once a connection is not allowed to begin, no reply ever comes, so every later packet of it is new as well. The exception is sing-box's own traffic: after sing-box closes a connection, the kernel still sends acknowledgements and resets for it, and those packets have no socket, hence no owner. Without `--ctstate NEW` the rule dropped them and the tunnel broke on every closed connection.

### No IPv6 without an exit's IPv6

An exit without an IPv6 address gives the sandbox none: the TUN then has an IPv4 address only, and no IPv6 route. A connection to an IPv6 address fails at once and the application falls back to IPv4 — rather than being accepted by the TUN and then waiting for a timeout, which is what happens when a proxy has nowhere to send the packet. Give the profile the exit's IPv6 address (`exit.ipv6`) when the server has one: the tunnel has both families then, and the exit check verifies both.

### DNS

Port 53 is hijacked at the TUN (`hijack-dns` for DNS packets and for the port), and names are resolved over DoH at `1.1.1.1` through the tunnel (`detour: exit`; in sing-box's current DNS format a server goes direct unless `detour` is set). The tool container gets `1.1.1.1` as its resolver, so nothing asks the host's, and Docker's embedded resolver is not listening in this namespace.

The exit server itself is reached by address, never by name: a name would have to be resolved before the tunnel is up, and the only way to do that is directly. That is why `avs profile set` resolves a hostname once, on the host, and stores the address ([profiles.md](profiles.md)).

## Fail-closed

There is no code path that falls back to a direct connection, because there is no direct connection to fall back to: the tool container cannot reach `eth0`, and the tunnel's own route to the server is the only way out. What can happen is that the tunnel stops working: the server is down, the network changed, the credentials were revoked, sing-box was killed. Then the namespace simply has no network. The storm (`test/storm.py`) exercises each of these and judges by what the outside world answers.

The exit server's address is checked from the inside by `shared/egress-check.sh`, one script in every image:

- as the tunnel's healthcheck, every 30 seconds;
- again in every tool container's entrypoint, before the tool starts.

It asks up to four IPv4 and three IPv6 echo services which address they see. Two must name the exit address and none may name another; an address other than the exit's fails the check at once. The observed addresses are never printed: the wrong one could be the host's.

`avs verify` runs the same checks by hand, plus the tool's own sandbox and the storm. It refuses to run while the host itself leaves through the exit address — with a VPN to the same server switched on, the echo services would report the same address for a direct connection, and the report would prove nothing (`AVS_ALLOW_VPN=1` overrides, for a functional pass only).

## The life of the tunnel

The launcher's `lib/tunnel.sh` owns it:

- **Started once, reused.** The profile is copied to a stable path (`$TMPDIR/avs-run/tunnel_profile`) for the tunnel's life. A new path on every launch would make compose see a changed configuration and recreate the tunnel under running sessions.
- **Never under a session.** If sessions are running and the tunnel is unhealthy, a new launch waits up to 90 seconds and then fails with the reason; it never recreates the tunnel. A changed profile waits for the last session to end.
- **Reaped after a crash.** Each launch first removes what a killed launcher left: a tunnel without sessions that is stopped or older than two minutes, temporary directories older than an hour. A younger tunnel is left alone: another launch may be bringing its session up.
- **One at a time.** A `noclobber` lock file holding the launcher's PID; a lock of a process that is gone is stale.
- **Gone with the last session**, unless `AVS_IDLE_STOP` keeps it warm for a number of minutes.

Four of these times are the e2e's to shorten, so that a test waits seconds where a user would wait minutes: `AVS_HEALTH_INTERVAL` (the healthcheck, 30 s), `AVS_HEALTH_START` (its start period, 20 s), `AVS_TUNNEL_WAIT` (the wait under sessions, 90 s) and `AVS_STALE_AFTER` (the age of a tunnel without sessions, 120 s). The defaults are the ones above; a user never needs to set them.
## The tool container

What a tool container is given, in `compose.yaml`:

| | |
|---|---|
| user | the host user's uid and gid, so project files stay theirs |
| capabilities | none; `no-new-privileges` |
| seccomp | `seccomp/userns.json`: Docker's default profile plus unprivileged user namespaces, which bubblewrap needs for Codex CLI's and Claude Code's own sandboxes. Passed explicitly: Docker Desktop reports its daemon default as "unconfined" |
| AppArmor | `apparmor=unconfined`: on a host with AppArmor (Ubuntu, for one), Docker's default profile denies the mounts bubblewrap makes for its sandbox. Where there is no AppArmor it is nothing. No capabilities, the read-only root and the seccomp profile remain |
| filesystem | read-only root; `/tmp`, `/var/tmp`, `/run` as tmpfs; the project at the path it has on the host (`/host/<path>`); one volume per tool, `avs-home-<tool>`, as `/home/dev`: the image makes that directory writable by any uid, because Docker creates the volume from it with its mode, and a session of another uid (every Linux user that is not 501) could not write to its own home otherwise |
| limits | 2048 processes, 2 GiB of memory (`AVS_PIDS_LIMIT`, `AVS_MEM_LIMIT`) |
| network | the tunnel's namespace, and nothing else |

The entrypoint (`base/entrypoint.sh`) gives a uid the image does not know a passwd entry through `nss_wrapper`, runs the tool image's own first-run preparations (`/etc/avs/entrypoint.d/`), checks the exit, and only then runs the command. `AVS_SKIP_GATE=1` bypasses the gate for the project's own checks; nothing sets it in a session.

The agent's commits carry the host's git identity: the launcher reads `user.name` and `user.email` from the global configuration and passes them as `GIT_AUTHOR_*` and `GIT_COMMITTER_*`.

## Images

Every image is tagged with a fingerprint of what goes into it, so a changed lockfile, pin or script means a new image and an old one is never reused by mistake:

- `avs/tunnel`: its Dockerfile and every file the Dockerfile copies from the checkout — the entrypoint, the wrapper that picks the iptables backend, the egress check, and the two lists of the kinds of outbound and endpoint;
- `avs/base`: its Dockerfile, entrypoint, and the egress check;
- `avs/<tool>`: the base tag and every file of the tool's directory (or, for a user's tool, its one file); a tool's Dockerfile copies from that directory and nowhere else.

The lint holds the first two lists against the COPY lines of their Dockerfiles, so that the next file copied into an image is not left out of its tag.

Base images are pinned by digest. The built-in tools come from lockfiles with the integrity npm recorded, installed with `npm ci --ignore-scripts`: no install script of any package runs at build time. Where a tool's postinstall does matter (Claude Code copies its platform's binary over a placeholder; OpenCode does the same), the Dockerfile links the binary directly, or — for a user's tool — the definition file says that scripts are allowed and why ([tools.md](tools.md)).

A user's tool has no Dockerfile of its own. `avs tools add` copies the definition into `tools.d/`, writes a Dockerfile from `TOOL_INSTALL`, and a compose file that makes the tool extend the `tool` service — the shape every tool service has. The launcher adds that file to its own when it is there.

## The sign-in through the tunnel

A sign-in has two parts: what the tool does inside the sandbox, and a page in a browser. The page must come from the exit too, and relying on a VPN of the whole computer is what the project exists to avoid. So `avs login`:

1. starts the tunnel with a SOCKS inbound (`AVS_SOCKS=1`), published on the host's loopback only (`127.0.0.1:17895`);
2. restricts that inbound in the namespace with an `INPUT` rule: only the Docker gateway may reach port 1080, which is where the published port arrives from;
3. asks the echo services through that very proxy, and opens no browser until the exit is confirmed;
4. opens a temporary browser profile forced through the proxy (`--proxy-server`, DNS through the proxy, WebRTC without direct UDP, QUIC off), first on a leak-test page, then on the tool's sign-in page;
5. runs the tool's `TOOL_LOGIN` inside the sandbox.

The proxy has no direct path by construction. If a tool's sign-in listens on loopback for the browser's callback (`TOOL_LOGIN_PORTS`), the ports are published on the loopback for the life of that tunnel.

## Profiles

```
{ "exit":     { "ipv4": "203.0.113.10", "ipv6": "2001:db8::10" },
  "outbound": { a sing-box outbound } }
```
or, for WireGuard, `"endpoint"` instead of `"outbound"`: in sing-box 1.11 and later a WireGuard interface is an endpoint, not an outbound. Exactly one of the two.

The outbound or endpoint is taken as the user wrote it, under three limits, checked by the tunnel before it renders anything:

- the type is one of the single-server kinds (`shared/outbound-types`; `shared/endpoint-types` for endpoints) — not `direct`, `block`, `dns`, `selector` or `urltest`;
- its tag is `exit`, whatever it said;
- it names a server and a port.

The tunnel's config is then small: the TUN inbound, the DoH server with `detour: exit`, the outbound under the tag `exit` (and with an endpoint, `block` as the only outbound, so that sing-box adds no implicit direct one), and `final: exit`.

`entrypoint.sh --check` validates a profile and the config it renders to without root, a firewall, or the network. `test/profiles.sh` runs it over every example; CI runs that on every push.

## Portability

The launcher is bash 3.2 (what macOS ships) with no bashisms of later versions. What differs by platform:

- the profile: the Keychain on a Mac, a file of mode 600 elsewhere;
- `sha256sum` or `shasum`, GNU or BSD `date` and `nc`;
- the browser: the applications in `/Applications` on a Mac, the commands on the `PATH` elsewhere;
- notifications: `osascript`, `notify-send`, or none.

The Linux path is exercised in CI on Ubuntu, where the whole suite runs against a WireGuard peer created for the test ([test/ci.sh](../test/ci.sh)).

These are the shell's differences, and they are what the launcher in Go does away with, one command at a time: [the decision record](decisions/0001-the-launcher-in-go.md) lists them and the order of the move.
