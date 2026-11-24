#!/usr/bin/env python3
"""An echo server for the tests: answers, as text, the address a request came
from. Used by test/ci.sh behind the WireGuard peer, where that address is the
proof of the path: the tunnel's inside address for traffic that went through
the peer, something else for traffic that did not."""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = self.client_address[0].encode() + b"\n"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1]) if len(sys.argv) > 1 else 8080), Handler).serve_forever()
