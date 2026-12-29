#!/usr/bin/env python3
"""Minimal authenticated HTTPS static server for the private Android update channel.

Serves ONLY allowlisted files (manifest.json, manifest.json.sig, *.apk) from a
read-only directory on loopback (127.0.0.1:18568). Requires Bearer token auth.
"""
import argparse
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import ssl

ALLOWED = re.compile(r"^(?:manifest\.json(?:\.sig)?|inspector-assistant-private-[A-Za-z0-9.+_-]+\.apk)$")


def make_handler(root: Path, token: str):
    expected = f"Bearer {token}".encode("utf-8")

    class Handler(BaseHTTPRequestHandler):
        server_version = "InspectorUpdateChannel"

        def log_message(self, *_):
            # Never log tokens, headers, or user paths.
            pass

        def _send_error(self, code: int):
            self.send_response(code)
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_GET(self):
            auth = self.headers.get("Authorization", "").encode("utf-8")
            if not hmac.compare_digest(auth, expected):
                return self._send_error(401)
            rel = self.path.split("?", 1)[0].lstrip("/")
            if not ALLOWED.fullmatch(rel):
                return self._send_error(404)
            target = (root / rel).resolve()
            if target.parent != root.resolve() or not target.is_file():
                return self._send_error(404)
            if rel.endswith(".apk"):
                ctype = "application/vnd.android.package-archive"
                cache = "private, immutable, max-age=31536000"
            elif rel.endswith(".json"):
                ctype = "application/json; charset=utf-8"
                cache = "no-store"
            else:
                ctype = "text/plain; charset=ascii"
                cache = "no-store"
            size = target.stat().st_size
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", cache)
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            with target.open("rb") as f:
                while chunk := f.read(64 * 1024):
                    self.wfile.write(chunk)

        def do_POST(self):
            return self._send_error(405)

    return Handler


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--root", required=True, type=Path)
    p.add_argument("--token-file", required=True, type=Path)
    p.add_argument("--cert", required=True, type=Path)
    p.add_argument("--key", required=True, type=Path)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=18568)
    args = p.parse_args()

    token = args.token_file.read_text(encoding="utf-8").strip()
    if len(token) < 24:
        raise SystemExit("Channel token must be at least 24 characters")

    server = ThreadingHTTPServer((args.host, args.port), make_handler(args.root, token))
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(certfile=str(args.cert), keyfile=str(args.key))
    server.socket = ctx.wrap_socket(server.socket, server_side=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
