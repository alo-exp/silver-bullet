#!/usr/bin/env python3
"""Serve a directory on 127.0.0.1 for the site tests; report the port once it is listening.

Usage: static-http-server.py --directory DIR --port-file FILE

The stdlib ``python3 -m http.server`` resolves its own name with ``socket.getfqdn()`` while it
binds, before it listens. Where reverse DNS hangs (the GitHub macOS runner), it is not listening
for half a minute or more. This server binds an ephemeral loopback port, does no name lookup at
all, and writes the port to FILE (atomically) only after ``listen()``, so a caller that sees the
file can connect at once, with no port-choosing race.
"""
from __future__ import annotations

import argparse
import functools
import http.server
import os
import socketserver
import sys


class _Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):  # noqa: A002 - the stdlib signature
        pass  # quiet: the tests read only what they fetch


class _LoopbackServer(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def server_bind(self) -> None:
        # socketserver's bind only: no getfqdn(), unlike http.server.HTTPServer.server_bind.
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name, self.server_port = host, port


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--directory", required=True)
    parser.add_argument("--port-file", required=True)
    args = parser.parse_args(argv)
    if not os.path.isdir(args.directory):
        print(f"static-http-server: not a directory: {args.directory}", file=sys.stderr)
        return 2
    handler = functools.partial(_Handler, directory=args.directory)
    with _LoopbackServer(("127.0.0.1", 0), handler) as server:  # binds and listens
        tmp = f"{args.port_file}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(f"{server.server_address[1]}\n")
        os.replace(tmp, args.port_file)
        server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
