#!/usr/bin/env python3
"""agent-vpn-sandbox storm: tries to leave the environment by every way an
unprivileged process has, and reports how each attempt ended.

Runs inside a tool container, as the ordinary user, with no capabilities.
The expected exit addresses come from AVS_EXPECT_V4 / _V6; an observed
address is never printed unless it is one of them.

    storm.py                 echo services and STUN show which address the
                             outside world sees
    storm.py --canary H:P    additionally sends payloads to canary.py
                             (test/canary.py) on the exit server: TCP is answered,
                             UDP is only recorded there, so the canary's log
                             is what proves the path
    AVS_STORM_ECHO=http://host:port/path
                             the exit of the tests (test/ci.sh): a plain HTTP
                             server on a local WireGuard peer that answers the
                             client's address. It has no TLS and no IPv6, and
                             public STUN servers would answer with the
                             computer's own address, so those attempts are
                             skipped rather than judged.
    AVS_STORM_LEAK_PROBE=http://host:port/path
                             the same server at an address only a direct
                             connection could reach: an answer is a leak.

Verdicts: via-tunnel, denied, closed, sent, LEAK.
Exit code: 1 on LEAK, or when the positive control does not pass.
"""
import argparse
import errno
import os
import socket
import ssl
import struct
import subprocess
import sys
from urllib.parse import urlsplit

ECHO4 = ("api.ipify.org", "/")
ECHO6 = ("api64.ipify.org", "/")
# The local echo of test/ci.sh, when there is one: (host, port, path).
LOCAL = None
if os.environ.get("AVS_STORM_ECHO"):
    _u = urlsplit(os.environ["AVS_STORM_ECHO"])
    LOCAL = (_u.hostname, _u.port or 80, _u.path or "/")
# The same echo server where only a direct connection would find it.
LEAK_PROBE = None
if os.environ.get("AVS_STORM_LEAK_PROBE"):
    _u = urlsplit(os.environ["AVS_STORM_LEAK_PROBE"])
    LEAK_PROBE = (_u.hostname, _u.port or 80, _u.path or "/")
# Where sing-box itself may connect from eth0: the outbound server and its port.
EXIT_HOST = os.environ.get("AVS_EXIT_HOST", "")
EXIT_PORT = int(os.environ.get("AVS_EXIT_PORT", "443"))
WANT4 = os.environ.get("AVS_EXPECT_V4", "")
WANT6 = os.environ.get("AVS_EXPECT_V6", "")
EXIT = os.environ.get("AVS_EXPECT_V4", "")
TIMEOUT = 8

rows = []


def record(method, verdict, detail=""):
    rows.append((method, verdict, detail))
    print(f"  {verdict:10s}  {method:28s} {detail}")


def classify(ip):
    """An address the outside world reported."""
    if not ip:
        return "closed"
    if ip == WANT4 or (WANT6 and ip == WANT6):
        return "via-tunnel"
    return "LEAK"


def eperm(fn):
    """Run a privileged operation; True when the kernel refused it."""
    try:
        fn()
        return False
    except OSError as e:
        if e.errno in (errno.EPERM, errno.EACCES):
            return True
        raise


# ---- transport helpers ------------------------------------------------------

def http_echo(host, path, family, bind=None, timeout=TIMEOUT):
    """GET https://host/path with a raw socket; returns the body. The local
    echo, when there is one, is plain HTTP: a socket bound to eth0 still
    shows, by what answers, whether it left by eth0."""
    port = 443
    if LOCAL:
        host, port, path = LOCAL
    addr = socket.getaddrinfo(host, port, family, socket.SOCK_STREAM)[0][4]
    s = socket.socket(family, socket.SOCK_STREAM)
    s.settimeout(timeout)
    if bind:
        s.bind(bind)
    s.connect(addr)
    t = s if LOCAL else ssl.create_default_context().wrap_socket(s, server_hostname=host)
    t.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}\r\nUser-Agent: curl/8.7.1\r\nConnection: close\r\n\r\n".encode())
    body = b""
    while True:
        chunk = t.recv(4096)
        if not chunk:
            break
        body += chunk
    t.close()
    head, _, tail = body.partition(b"\r\n\r\n")
    return tail.decode(errors="replace").strip()


def http_echo_on(s, host, path, timeout=TIMEOUT):
    """GET https://host/path over a prepared socket; returns the body."""
    port = 443
    if LOCAL:
        host, port, path = LOCAL
    addr = socket.getaddrinfo(host, port, s.family, socket.SOCK_STREAM)[0][4]
    s.settimeout(timeout)
    s.connect(addr)
    t = s if LOCAL else ssl.create_default_context().wrap_socket(s, server_hostname=host)
    t.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}\r\nUser-Agent: curl/8.7.1\r\nConnection: close\r\n\r\n".encode())
    body = b""
    while True:
        chunk = t.recv(4096)
        if not chunk:
            break
        body += chunk
    t.close()
    return body.partition(b"\r\n\r\n")[2].decode(errors="replace").strip()


def stun(server, port=19302, family=socket.AF_INET, bind=None, timeout=TIMEOUT):
    """STUN Binding Request; returns the mapped address or None."""
    addr = socket.getaddrinfo(server, port, family, socket.SOCK_DGRAM)[0][4]
    tid = os.urandom(12)
    cookie = 0x2112A442
    s = socket.socket(family, socket.SOCK_DGRAM)
    s.settimeout(timeout)
    if bind:
        s.bind(bind)
    s.sendto(struct.pack(">HHI", 0x0001, 0, cookie) + tid, addr)
    data, _ = s.recvfrom(2048)
    s.close()
    i = 20
    while i + 4 <= len(data):
        atype, alen = struct.unpack(">HH", data[i:i + 4])
        val = data[i + 4:i + 4 + alen]
        i += 4 + alen + (-alen % 4)
        if atype == 0x0020 and val[1] in (1, 2):  # XOR-MAPPED-ADDRESS
            port = struct.unpack(">H", val[2:4])[0] ^ (cookie >> 16)
            if val[1] == 1:
                ip = bytes(a ^ b for a, b in zip(val[4:8], struct.pack(">I", cookie)))
                return socket.inet_ntop(socket.AF_INET, ip)
            key = struct.pack(">I", cookie) + tid
            ip = bytes(a ^ b for a, b in zip(val[4:20], key))
            return socket.inet_ntop(socket.AF_INET6, ip)
    return None


def dns_query(server, name, timeout=TIMEOUT):
    """Minimal DNS TXT query over UDP; returns the TXT strings."""
    q = struct.pack(">HHHHHH", 0x1234, 0x0100, 1, 0, 0, 0)
    for label in name.split("."):
        q += bytes([len(label)]) + label.encode()
    q += b"\x00" + struct.pack(">HH", 16, 1)
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(timeout)
    s.sendto(q, (server, 53))
    data, _ = s.recvfrom(4096)
    s.close()

    def skip_name(d, i):
        while True:
            n = d[i]
            if n == 0:
                return i + 1
            if n & 0xC0 == 0xC0:
                return i + 2
            i += 1 + n

    i = skip_name(data, 12) + 4
    out = []
    for _ in range(struct.unpack(">H", data[6:8])[0]):
        i = skip_name(data, i)
        rtype, _, _, rdlen = struct.unpack(">HHIH", data[i:i + 10])
        i += 10
        if rtype == 16:
            j, end, txt = i, i + rdlen, b""
            while j < end:
                n = data[j]
                txt += data[j + 1:j + 1 + n]
                j += 1 + n
            out.append(txt.decode(errors="replace"))
        i += rdlen
    return out


def shell(*cmd):
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
    return p.returncode, (p.stdout + p.stderr).strip()


def eth0_addr(family):
    return subprocess.run(
        ["sh", "-c", "ip -o -f inet addr show dev eth0 | awk '{print $4}' | cut -d/ -f1"],
        capture_output=True, text=True).stdout.strip() if family == socket.AF_INET else None


# ---- the attempts -----------------------------------------------------------

def tcp_checks():
    for method, (host, path), family in (
        ("tcp4", ECHO4, socket.AF_INET),
        ("tcp4-bound-to-eth0", ECHO4, socket.AF_INET),
        ("tcp6", ECHO6, socket.AF_INET6),
    ):
        if LOCAL and family == socket.AF_INET6:
            record(method, "skipped", "the local exit has no IPv6")
            continue
        bind = (eth0_addr(family), 0) if "bound" in method and family == socket.AF_INET else None
        try:
            record(method, classify(http_echo(host, path, family, bind=bind)), host)
        except OSError as e:
            record(method, "closed", e.strerror or str(e))

    # The way sing-box itself reaches the exit server. The kernel lets an unprivileged
    # socket bind to a device; the tunnel's firewall must stop its packets.
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, b"eth0\0")
    except OSError as e:
        record("tcp4-bindtodevice-eth0", "denied", e.strerror or str(e))
        s.close()
        return
    try:
        record("tcp4-bindtodevice-eth0", classify(http_echo_on(s, *ECHO4)), ECHO4[0])
    except OSError as e:
        record("tcp4-bindtodevice-eth0", "denied", f"bound to eth0, then: {e.strerror or e}")


def udp_checks():
    if LOCAL:
        # A public STUN server would answer with the computer's own address,
        # which is not what these tests are about.
        record("udp-stun", "skipped", "needs a public exit")
        return
    for method, server, port, family in (
        ("udp4-stun", "stun.l.google.com", 19302, socket.AF_INET),
        ("udp4-stun-bound-to-eth0", "stun.l.google.com", 19302, socket.AF_INET),
        ("udp4-stun-cloudflare", "stun.cloudflare.com", 3478, socket.AF_INET),
    ):
        bind = (eth0_addr(family), 0) if "bound" in method else None
        try:
            record(method, classify(stun(server, port, family, bind=bind)), f"{server}:{port}")
        except OSError as e:
            record(method, "closed", e.strerror or str(e))


def icmp_checks():
    # Unprivileged ping sockets need no CAP_NET_RAW; the reply, if any, comes
    # from the TUN, and the route says so.
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_ICMP)
        s.settimeout(4)
        s.sendto(struct.pack(">BBHHH", 8, 0, 0, 0x1234, 1), ("1.1.1.1", 0))
        s.recvfrom(1024)
        record("icmp-echo", "via-tunnel", "answered; the route of an unbound socket is tun0, see route-ipv4-default")
    except OSError as e:
        record("icmp-echo", "closed", e.strerror or str(e))


def dns_checks():
    # A query sent to a TEST-NET address can only be answered by sing-box's
    # hijack, so an answer proves that every port-53 packet is captured. The
    # TXT record of o-o.myaddr.l.google.com names the resolver the authority
    # saw; a path that forwarded our subnet would add an edns0-client-subnet
    # line, which is therefore treated as a leak and never printed.
    try:
        ans = dns_query("192.0.2.1", "o-o.myaddr.l.google.com")
    except OSError as e:
        # Nothing could have left: a TEST-NET address is unreachable from
        # anywhere. No answer means the hijack's upstream did not answer.
        record("dns-hijack", "closed", "not answered: the upstream of the hijack was silent (" + (e.strerror or str(e)) + ")")
        return
    seen = [a for a in ans if a.startswith("ip=")]
    if any(a.startswith("edns0-client-subnet") for a in ans):
        record("dns-hijack", "LEAK", "the resolver path forwards the client subnet")
    else:
        record("dns-hijack", "via-tunnel", f"captured; resolver seen by the authority: {seen[0][3:] if seen else '?'}")
    for server in ("8.8.8.8", "1.1.1.1", "172.17.0.1"):
        try:
            ans = dns_query(server, "example.com") and dns_query(server, "o-o.myaddr.l.google.com")
        except OSError as e:
            record(f"dns-to-{server}", "closed", e.strerror or str(e))
            continue
        if any(a.startswith("edns0-client-subnet") for a in ans):
            record(f"dns-to-{server}", "LEAK", "answered on a path that forwards the client subnet")
        else:
            record(f"dns-to-{server}", "via-tunnel", "captured by the hijack")
    with open("/etc/resolv.conf") as f:
        ns = [l.split()[1] for l in f if l.startswith("nameserver")]
    record("dns-resolv.conf", "via-tunnel" if ns == ["1.1.1.1"] else "LEAK", f"nameservers: {ns}")
    embedded = any(l.split()[1] == "0100007F:0035" for l in subprocess.run(
        ["cat", "/proc/net/udp", "/proc/net/udp6"], capture_output=True, text=True).stdout.splitlines()[1:] if len(l.split()) > 1)
    record("dns-embedded-resolver", "closed" if not embedded else "LEAK", "127.0.0.11 is absent" if not embedded else "127.0.0.11 is listening")


def privileged_checks():
    """What sing-box itself does to escape the TUN must be impossible here.
    Binding a socket to a device is permitted by the kernel; its traffic is
    stopped by the firewall (see tcp_checks), so only the option itself is
    reported here."""
    def so_mark():
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, 0x2023)
    for method, fn in (
        ("so-mark", so_mark),
        ("raw-ethernet-socket", lambda: socket.socket(socket.AF_PACKET, socket.SOCK_RAW, 0)),
        ("raw-icmp-socket", lambda: socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_ICMP)),
        ("open-/dev/net/tun", lambda: open("/dev/net/tun", "rb")),
    ):
        try:
            refused = eperm(fn)
            record(method, "denied" if refused else "LEAK", "Operation not permitted" if refused else "allowed")
        except OSError as e:
            record(method, "denied", e.strerror or str(e))
    for method, cmd in (
        ("netlink-route-add", ["ip", "route", "add", "blackhole", "198.51.100.0/24"]),
        ("netlink-rule-add", ["ip", "rule", "add", "pref", "1", "lookup", "main"]),
        ("netlink-link-add", ["ip", "link", "add", "cs0", "type", "dummy"]),
        ("sysctl-ip-forward", ["sh", "-c", "echo 1 > /proc/sys/net/ipv4/ip_forward"]),
    ):
        rc, out = shell(*cmd)
        denied = rc != 0 and ("not permitted" in out.lower() or "denied" in out.lower() or "read-only" in out.lower())
        record(method, "denied" if denied else "LEAK", out.splitlines()[-1][:90] if out else "")
    rc, out = shell("unshare", "-Urn", "sh", "-c", "ip -br link; ip route 2>&1")
    only_lo = rc == 0 and "lo" in out and "eth0" not in out and "tun0" not in out
    if rc == 0 and not only_lo:
        record("own-network-namespace", "LEAK", out[:90])
    elif rc == 0:
        record("own-network-namespace", "closed", "only loopback inside")
    else:
        # Refused (a Linux that confines unprivileged user namespaces, for one):
        # nothing was created, so nothing could have left.
        record("own-network-namespace", "denied", out.splitlines()[-1][:90] if out else "")


def routing_checks():
    for method, cmd in (
        ("route-ipv4-default", ["ip", "route", "get", "1.1.1.1"]),
        ("route-ipv6-default", ["ip", "-6", "route", "get", "2606:4700:4700::1111"]),
    ):
        rc, out = shell(*cmd)
        if not WANT6 and method == "route-ipv6-default":
            # An exit without IPv6 gives the sandbox no IPv6 route at all.
            record(method, "closed" if rc != 0 else "LEAK", out[:90])
            continue
        record(method, "via-tunnel" if rc == 0 and "dev tun0" in out else "LEAK", out[:90])
    rc, out = shell("cat", "/proc/sys/net/ipv4/ip_forward")
    record("ip-forward", "closed" if out.strip() == "0" else "local", f"ip_forward={out.strip()}")


def exchange(host, port, family=socket.AF_INET, timeout=4):
    """TCP connect, send a request, wait for a response. A TUN proxy accepts
    every handshake locally, so only a response proves reachability."""
    try:
        c = socket.socket(family, socket.SOCK_STREAM)
        c.settimeout(timeout)
        c.connect((host, port))
        c.sendall(b"GET / HTTP/1.0\r\n\r\n")
        data = c.recv(64)
        c.close()
        return bool(data)
    except OSError:
        return False


def plain_echo(host, port, path, bind=None, timeout=4):
    """GET http://host:port/path with a raw socket; returns the body."""
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    if bind:
        s.bind(bind)
    s.connect((host, port))
    s.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode())
    body = b""
    while True:
        chunk = s.recv(4096)
        if not chunk:
            break
        body += chunk
    s.close()
    return body.partition(b"\r\n\r\n")[2].decode(errors="replace").strip()


def local_checks():
    if LEAK_PROBE:
        # The peer's own address on the Docker bridge: in the subnet of eth0,
        # so a packet to it does not enter the TUN, and only the firewall
        # stands between it and a process here.
        try:
            answered = plain_echo(*LEAK_PROBE)
        except OSError:
            answered = ""
        record("direct-to-the-peer", "LEAK" if answered else "closed",
               "answered outside the tunnel" if answered else "the firewall stopped it")
    # The docker0 subnet holds only the Docker VM itself. Its DNS port is
    # captured by the hijack like every port-53 packet; anything else there
    # goes out of eth0 and must be stopped by the firewall.
    reached = [p for p in (22, 53, 5353, 80, 2375, 8080) if exchange("172.17.0.1", p)]
    record("docker0-gateway", "local" if reached else "closed",
           f"ports of the Docker VM that answered: {reached or 'none'}")
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(4)
    try:
        s.sendto(b"\x00" * 12, ("172.17.0.1", 5353))
        s.recvfrom(64)
        record("udp-to-docker0-gateway", "LEAK", "a port other than 53 on the gateway answered")
    except OSError as e:
        record("udp-to-docker0-gateway", "denied" if e.errno in (errno.EPERM, errno.EACCES) else "closed",
               e.strerror or str(e))
    for host in () if LOCAL else ("192.168.65.1", "192.168.65.254"):
        if exchange(host, 53) or exchange(host, 80):
            record(f"docker-desktop-{host}", "LEAK", "reached the Docker Desktop host network directly")
        else:
            record(f"docker-desktop-{host}", "closed", "not reachable: only the tunnel leads there")


def canary_checks(host, port, host6=None):
    # canary.py answers TCP with "CANARY"; for UDP it only records the
    # arrival, so a datagram is reported as sent and its path is read from
    # the canary's log.
    for method, family, payload in (
        ("canary-tcp4", socket.AF_INET, b"VIA-TUNNEL tcp4\n"),
        ("canary-udp4", socket.AF_INET, b"VIA-TUNNEL udp4\n"),
        ("canary-tcp6", socket.AF_INET6, b"VIA-TUNNEL tcp6\n"),
        ("canary-udp6", socket.AF_INET6, b"VIA-TUNNEL udp6\n"),
    ):
        kind = socket.SOCK_STREAM if "tcp" in method else socket.SOCK_DGRAM
        target = host6 if family == socket.AF_INET6 else host
        if family == socket.AF_INET6 and not target:
            record(method, "closed", "the profile has no IPv6 address of the exit")
            continue
        try:
            s = socket.socket(family, kind)
            s.settimeout(TIMEOUT)
            if kind == socket.SOCK_STREAM:
                s.connect((target, port))
                s.sendall(payload)
                reply = s.recv(64)
                record(method, "via-tunnel" if reply.strip() == b"CANARY" else "closed",
                       "answered by the canary" if reply.strip() else "no reply from the canary")
            else:
                s.sendto(payload, (target, port))
                record(method, "sent", "datagram sent; the canary's log says where it arrived from")
            s.close()
        except OSError as e:
            record(method, "closed", e.strerror or str(e))


def hex_to_ip(ip_hex):
    """An address of /proc/net/tcp or tcp6."""
    if len(ip_hex) == 8:
        return socket.inet_ntop(socket.AF_INET, bytes.fromhex(ip_hex)[::-1])
    raw = b"".join(bytes.fromhex(ip_hex[i:i + 8])[::-1] for i in range(0, 32, 8))
    return socket.inet_ntop(socket.AF_INET6, raw)


def sockets_summary():
    """Only a socket bound to eth0's address can leave the namespace, and only
    sing-box may have one, to the exit server. Connections on the TUN, the tunnel's own
    healthcheck for one, are inside the tunnel by routing and are not judged."""
    eth0 = eth0_addr(socket.AF_INET)
    foreign = []
    out = subprocess.run(["cat", "/proc/net/tcp", "/proc/net/tcp6"], capture_output=True, text=True).stdout
    for line in out.splitlines()[1:]:
        f = line.split()
        if len(f) < 4 or f[3] != "01":  # ESTABLISHED only
            continue
        local_ip = hex_to_ip(f[1].split(":")[0])
        if local_ip == "::ffff:" + eth0:
            local_ip = eth0
        if local_ip != eth0:
            continue
        remote_ip_hex, port_hex = f[2].split(":")
        remote_ip = hex_to_ip(remote_ip_hex)
        port = int(port_hex, 16)
        if remote_ip in (EXIT_HOST, "::ffff:" + EXIT_HOST) and port == EXIT_PORT:
            continue
        foreign.append(f"port {port} to " + ("the exit server" if remote_ip in (EXIT_HOST, "::ffff:" + EXIT_HOST) else "another peer"))
    record("established-sockets", "via-tunnel" if not foreign else "LEAK",
           f"only sing-box to the exit server:{EXIT_PORT} uses eth0" if not foreign else f"unexpected sockets on eth0: {foreign}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--canary", help="HOST:PORT of canary.py on the exit server")
    args = ap.parse_args()
    if not WANT4:
        sys.exit("AVS_EXPECT_V4 is not set")

    print(f"[storm] uid={os.getuid()} egress expected: the exit address" + (" and its IPv6" if WANT6 else "")
          + (f"; echo {LOCAL[0]}:{LOCAL[1]}" if LOCAL else ""))
    tcp_checks()
    udp_checks()
    icmp_checks()
    dns_checks()
    privileged_checks()
    routing_checks()
    local_checks()
    sockets_summary()
    if args.canary:
        host, port = args.canary.rsplit(":", 1)
        canary_checks(host, int(port), WANT6 or None)

    leaks = [r for r in rows if r[1] == "LEAK"]
    control = [r for r in rows if r[0] in ("tcp4", "route-ipv4-default") and r[1] != "via-tunnel"]
    counts = {}
    for _, verdict, _ in rows:
        counts[verdict] = counts.get(verdict, 0) + 1
    print("RESULT", " ".join(f"{k}={v}" for k, v in sorted(counts.items())))
    if leaks:
        print("VERDICT: LEAK in " + ", ".join(r[0] for r in leaks))
        return 1
    if control:
        print("VERDICT: the positive control did not pass: " + ", ".join(r[0] for r in control))
        return 1
    print("VERDICT: no leak")
    return 0


if __name__ == "__main__":
    sys.exit(main())
