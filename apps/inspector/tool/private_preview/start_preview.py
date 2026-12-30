#!/usr/bin/env python3
"""Serve a sealed Inspector Assistant review bundle on this computer only."""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import re
import shutil
import socket
import sys
from urllib.parse import unquote, urlsplit

HOST, PORT = "127.0.0.1", 17357
URL = f"http://{HOST}:{PORT}/"
REQUIRED = {"index.html", "main.dart.js", "flutter_bootstrap.js", "sqlite3.wasm", "drift_worker.js"}
METADATA = {"inspector-shell.js", "SOURCE_COMMIT"}
MIME = {
    ".html": "text/html; charset=utf-8", ".js": "application/javascript",
    ".mjs": "application/javascript", ".wasm": "application/wasm",
    ".json": "application/json", ".css": "text/css", ".pdf": "application/pdf",
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".svg": "image/svg+xml", ".webp": "image/webp", ".ttf": "font/ttf",
    ".otf": "font/otf", ".woff": "font/woff", ".woff2": "font/woff2",
    ".txt": "text/plain; charset=utf-8",
}


def safe_file(root, name):
    if not re.fullmatch(r"[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*", name):
        raise ValueError("Invalid asset name")
    if any(part.startswith(".") for part in name.split("/")):
        raise ValueError("Invalid asset path")
    path = root.joinpath(*name.split("/"))
    # No aliases or links, including Windows directory junctions. Check on each
    # read, not just at startup; unrelated files added to the bundle stay private.
    real = path.resolve(strict=True)
    if real != path or not real.is_file():
        raise ValueError("Not a regular release asset")
    return real


def release_assets(root):
    expected = root.parent.resolve(strict=True) / root.name
    if root.resolve(strict=True) != expected or not expected.is_dir():
        raise ValueError("web must be a plain directory beside the launcher")
    root = expected
    source = safe_file(root, "SOURCE_COMMIT").read_text(encoding="ascii").strip()
    if not re.fullmatch(r"[a-f0-9]{40}", source):
        raise ValueError("Missing or invalid SOURCE_COMMIT")
    shell = safe_file(root, "inspector-shell.js").read_text(encoding="utf-8")
    manifest = re.search(r"^const digestByPath = (\{[^\n]*\});\s*$", shell, re.MULTILINE)
    if manifest is None:
        raise ValueError("The Flutter build has not been sealed")
    entries = json.loads(manifest.group(1))
    if not isinstance(entries, dict) or not REQUIRED <= entries.keys():
        raise ValueError("Incomplete sealed asset manifest")
    for name, digest in entries.items():
        if not isinstance(digest, str) or not re.fullmatch(r"sha256-[A-Za-z0-9+/]{43}=", digest):
            raise ValueError("Invalid sealed asset digest")
        safe_file(root, name)
    return root, frozenset(entries) | METADATA


class PortUnavailable(OSError):
    """The dedicated review origin could not be opened."""


class PreviewServer(ThreadingHTTPServer):
    daemon_threads = True
    # On Windows, sharing a listening socket can serve the wrong local release.
    allow_reuse_address = os.name != "nt"

    def server_bind(self):
        if os.name == "nt" and hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()


class PreviewHandler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass  # No URL/request logging; the server has no upload handler.

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "frame-ancestors 'none'; base-uri 'self'")
        super().end_headers()

    def do_GET(self):
        self.send_asset(body=True)

    def do_HEAD(self):
        self.send_asset(body=False)

    def send_asset(self, body):
        if self.headers.get("Host") != f"{HOST}:{self.server.server_port}":
            self.send_error(403)
            return
        try:
            url = urlsplit(self.path)
            path = unquote(url.path, errors="strict")
            name = "index.html" if path == "/" else path[1:]
            if url.scheme or url.netloc or not path.startswith("/") or name not in self.server.assets:
                raise ValueError("Not a sealed release asset")
            file = safe_file(self.server.root, name)
            handle = file.open("rb")
        except (OSError, RuntimeError, ValueError):
            self.send_error(404)
            return
        with handle:
            self.send_response(200)
            kind = "text/plain; charset=utf-8" if name == "SOURCE_COMMIT" else MIME.get(file.suffix.lower(), "application/octet-stream")
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(os.fstat(handle.fileno()).st_size))
            self.end_headers()
            if body:
                try:
                    shutil.copyfileobj(handle, self.wfile)
                except (BrokenPipeError, ConnectionResetError):
                    pass  # Normal cancellation by a local browser.


def create_server(root, port=PORT):
    root, assets = release_assets(root)
    try:
        server = PreviewServer((HOST, port), PreviewHandler)
    except OSError as error:
        raise PortUnavailable(str(error)) from error
    server.root, server.assets = root, assets
    return server


def main():
    root = Path(__file__).resolve().parent / "web"
    try:
        server = create_server(root)
    except PortUnavailable as error:
        print(f"Cannot open {URL} - port {PORT} is busy or blocked.\nStop the other local process or contact your administrator. Keep this URL unchanged for drafts.\n{error}", file=sys.stderr)
        return 1
    except OSError as error:
        print(f"Review bundle could not start. Extract the complete ZIP before launching.\n{error}", file=sys.stderr)
        return 1
    except (RuntimeError, ValueError) as error:
        print(f"Review bundle is incomplete or invalid: {error}", file=sys.stderr)
        return 1
    print(f"Inspector Assistant | Private engineering review\nOpen {URL} in your browser.\nThis computer only. Use the supplied synthetic sample, not live inspection data.\nKeep the same URL and browser profile to retain local drafts. Export a backup before clearing browser data.\nPress Ctrl+C to stop serving new requests.", flush=True)
    with server:
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\nPreview server stopped.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
