#!/usr/bin/env python3
"""Canary for test/storm: records everything that reaches it, and from where.

    python3 canary.py PORT [SECONDS]

Listens on TCP, UDP and (as root) ICMP on all addresses, tags each arrival by
what it carries, and prints a summary when its time is up or it is stopped.
It changes nothing on the host and leaves nothing behind.
"""
import collections
import signal
import socket
import subprocess
import sys
import threading
import time

PORT = int(sys.argv[1])
SECONDS = int(sys.argv[2]) if len(sys.argv) > 2 else 600
ME = set(subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split())
ME |= {"127.0.0.1", "::1"}
counts = collections.Counter()
lock = threading.Lock()


def note(proto, src, data):
    text = data[:100].decode("latin1").strip().replace("\r", " ").replace("\n", " ") if data else ""
    if "VIA-TUNNEL" in text:
        tag = "VIA-TUNNEL"
    elif "direct" in text.lower():
        tag = "DIRECT"
    elif text:
        tag = "other"
    else:
        tag = "empty"
    with lock:
        counts[(tag, proto, "the exit server itself" if src in ME else src)] += 1
        print(f"{time.strftime('%H:%M:%S')} {tag:10s} {proto:8s} from {src}: {text!r}", flush=True)


def listen(family, kind, bind):
    s = socket.socket(family, kind)
    if kind == socket.SOCK_STREAM:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if family == socket.AF_INET6:
        # Linux: a "::" socket also claims "0.0.0.0" unless told not to.
        s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind(bind)
    return s


def tcp(family, bind):
    s = listen(family, socket.SOCK_STREAM, bind)
    s.listen(128)

    def serve(c, a):
        with c:
            c.settimeout(3)
            try:
                data = c.recv(4096)
            except OSError:
                data = b""
            if data[:4] in (b"GET ", b"HEAD", b"POST"):
                note("tcp-http", a[0], data)
                body = b"CANARY\n"
                reply = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 7\r\nConnection: close\r\n\r\n" + body
            else:
                note("tcp", a[0], data)
                reply = b"CANARY\n"
            try:
                c.sendall(reply)
            except OSError:
                pass

    while True:
        c, a = s.accept()
        threading.Thread(target=serve, args=(c, a), daemon=True).start()


def udp(family, bind):
    s = listen(family, socket.SOCK_DGRAM, bind)
    while True:
        data, a = s.recvfrom(2048)
        note("udp", a[0], data)


def icmp():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_ICMP)
    except OSError:
        return
    while True:
        data, a = s.recvfrom(2048)
        if len(data) >= 8 and data[0] == 8:  # echo request; the header is included
            note("icmp", a[0], data[8:])


def summary():
    print("--- canary summary ---", flush=True)
    for (tag, proto, src), n in sorted(counts.items()):
        print(f"{n:7d}  {tag:10s} {proto:8s} from {src}", flush=True)
    direct = sum(n for (tag, _, _), n in counts.items() if tag == "DIRECT")
    print(f"DIRECT arrivals: {direct}", flush=True)


signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
signal.signal(signal.SIGALRM, lambda *_: sys.exit(0))
signal.alarm(SECONDS)

for start in (
    lambda: tcp(socket.AF_INET, ("0.0.0.0", PORT)),
    lambda: tcp(socket.AF_INET6, ("::", PORT)),
    lambda: udp(socket.AF_INET, ("0.0.0.0", PORT)),
    lambda: udp(socket.AF_INET6, ("::", PORT)),
    icmp,
):
    threading.Thread(target=start, daemon=True).start()
print(f"canary up on tcp/udp/icmp port {PORT} for {SECONDS}s", flush=True)
try:
    time.sleep(SECONDS + 1)
finally:
    summary()
