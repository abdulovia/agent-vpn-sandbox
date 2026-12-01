# Exit servers: the profile

The profile is a small JSON document with two parts: the address the outside world must see, and the sing-box outbound — or, for WireGuard, endpoint — that reaches the server. A third is optional: [the resolver](#the-resolver).

```json
{
  "exit": { "ipv4": "203.0.113.10", "ipv6": "2001:db8::10" },
  "outbound": {
    "type": "trojan",
    "server": "203.0.113.10",
    "server_port": 443,
    "password": "<the server's password>",
    "tls": { "enabled": true, "server_name": "vpn.example.com" }
  }
}
```

Store it with `avs profile set` (the JSON on standard input). It goes to the Keychain on a Mac, to `~/.config/avs/profile` (mode 600) elsewhere, or stays wherever `AVS_PROFILE_JSON` points. Never commit it.

## `exit`

| Field | Meaning |
|---|---|
| `ipv4` | required. The address the echo services must see. This is what the exit check verifies. |
| `ipv6` | optional. The address for IPv6, when the server has one and it should be checked too. Leave it out when the server has no IPv6: the sandbox then has no IPv6 route, a connection to an IPv6 address fails at once, and applications fall back to IPv4. |

`exit.ipv4` is not always `outbound.server`. A server behind a CDN or a load balancer is reached at one address and leaves from another; the exit check wants the latter.

## `outbound` or `endpoint`

Exactly one of them. Everything inside is a sing-box object of the kind `type` names, as [sing-box documents it](https://sing-box.sagernet.org/configuration/outbound/); the profile wraps it. The tunnel takes it as written, with three limits: the type must be one of the single-server kinds, the tag is `exit` whatever it said, and it must name a server and a port.

The kinds, one example each in [examples/profiles/](../examples/profiles/):

| Kind | Notes |
|---|---|
| [`wireguard`](../examples/profiles/wireguard.json) | an `endpoint`, not an `outbound`: since sing-box 1.11 a WireGuard interface is an endpoint. The peer's `address` and `port` are separate fields. The first peer is the exit. |
| [`shadowsocks`](../examples/profiles/shadowsocks.json) | `method` and `password` as on the server. |
| [`vless`](../examples/profiles/vless-reality.json) | with `tls.reality` and `utls`; `flow` is `xtls-rprx-vision` or absent. |
| [`trojan`](../examples/profiles/trojan.json) | `password`, and `tls.server_name` the certificate is for. |
| [`vmess`](../examples/profiles/vmess.json) | `uuid`, `security`, `alter_id` 0 in current practice. |
| [`hysteria2`](../examples/profiles/hysteria2.json) | UDP-based; `password`, and TLS. |
| [`tuic`](../examples/profiles/tuic.json) | UDP-based; `uuid` and `password`, `congestion_control`, and TLS with `alpn: ["h3"]`. |
| [`ssh`](../examples/profiles/ssh.json) | `user` with `password`, or a private key instead. The slowest of the kinds; fine for an agent's traffic. |
| [`anytls`](../examples/profiles/anytls.json) | `password`, and TLS. |
| `socks`, `http` | a proxy that does not encrypt by itself. The link from the computer to it is in the clear unless something else protects it; prefer one of the kinds above. |
| `tor` | sing-box's Tor support. The exit is not one address, so the exit check cannot verify it the way it does the others; set `exit.ipv4` to what the Tor exit will be, or expect the tunnel to stay unhealthy. |
| `shadowtls` | a wrapper to be combined with another kind; not one server on its own. |

Not accepted: `direct`, `block`, `dns` (nothing leaves), `selector` and `urltest` (the exit would not be one address, and the check could not verify it). The lists are [shared/outbound-types](../shared/outbound-types) and [shared/endpoint-types](../shared/endpoint-types).

### WireGuard, as an endpoint

```json
{
  "exit": { "ipv4": "203.0.113.10" },
  "endpoint": {
    "type": "wireguard",
    "address": ["10.8.0.2/32"],
    "private_key": "<the client's key>",
    "peers": [{ "address": "203.0.113.10", "port": 51820, "public_key": "<the server's key>", "allowed_ips": ["0.0.0.0/0"] }]
  }
}
```

`address` is the client's address inside the tunnel; `peers[0]` is the server. `allowed_ips` of `0.0.0.0/0` sends everything through it; add `::/0` when the server has IPv6.

## Hostnames are pinned to addresses

`outbound.server` and the endpoint's peer `address` may be hostnames. When the profile is stored, `avs profile set` resolves the name once, on the host, and replaces it with the first IPv4 address it found. Inside the tunnel the name could not be resolved without the tunnel already being up, and resolving it directly would be a lookup from the real address. The resolver's name is pinned the same way.

A file the launcher reads through `AVS_PROFILE_JSON` is taken as it is: give addresses there, not names — inside the tunnel nothing can resolve a name before the tunnel is up.

Where the protocol needs a server name for TLS and the profile gives none (`tls.server_name` empty or absent with `tls.enabled`), the original name is kept there, so the certificate still matches.

A name that resolves to several addresses is pinned to the first; `avs profile set` again after a change of the server's address.

## The resolver

Names are resolved over DNS-over-HTTPS through the tunnel, at `1.1.1.1` unless the profile says where. `dns` is optional; [examples/profiles/resolver.json](../examples/profiles/resolver.json) has all of it:

```json
"dns": {
  "server": "9.9.9.9",
  "name": "dns.quad9.net",
  "block": [ "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-category-ads-all.srs" ]
}
```

| Field | Meaning |
|---|---|
| `server` | required when `dns` is there. The resolver's address, IPv4 or IPv6 (an IPv6 one needs an exit with IPv6). A hostname is pinned to its first address when the profile is stored, as the server is. |
| `name` | optional. The name for TLS when the server is reached by its address but serves under a name. A hostname given as `server` ends up here when this is empty. |
| `port`, `path` | optional: `443` and `/dns-query` without them. |
| `block` | optional. URLs of sing-box rule-sets; what they list gets no answer at all. They are fetched through the exit when the tunnel starts. |

A rule-set is the one thing in a profile that is someone else's. It can only make a name get no answer, never send the traffic anywhere, and it is fetched over the tunnel like everything else.

## Exits that are not one address

A service that rotates its exit address — most commercial VPNs on their shared servers — cannot be verified by the exit check and is not supported yet. A commercial VPN that gives a fixed address and a configuration sing-box speaks works like any other server.

## Carrying the profile to another computer

```
avs profile export | pbcopy                # on this computer; a passphrase, asked twice
pbpaste | avs profile import               # on the other; the same passphrase
```

The blob is AES-256-CBC with PBKDF2; the passphrase never leaves the terminal; the clipboard is cleared after an import where there is a clipboard.

## Troubleshooting

- `avs doctor` says what is missing, in order: Docker, the profile, the images, the tunnel, the account.
- `avs logs --debug` restarts the tunnel with sing-box at debug level and prints its log. The log never contains a credential: the entrypoint masks every quoted string and every long token before anything reaches it.
- **The tunnel came up but is unhealthy**: sing-box runs and the exit check fails. `avs status` says which: an echo service saw another address (the profile's `exit.ipv4` is wrong, or the server NATs to something else), none answered (the server is unreachable, the credentials are rejected, or the protocol does not match), or not enough of them answered (the echo services are down; try again in a minute).
- **The tunnel did not come up**: the entrypoint refused the profile; `avs logs` has the reason in words. `docker run --rm -i --entrypoint /usr/local/bin/entrypoint.sh avs/tunnel:<tag> --check < exit.json` validates a profile on its own; `avs tools` does not print the tag, `docker images` does.
- **UDP-based kinds** (Hysteria2, TUIC) need UDP to the server from the computer's network; a network that blocks UDP blocks them. WireGuard too.
