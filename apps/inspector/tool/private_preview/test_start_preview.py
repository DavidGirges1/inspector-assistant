"""Functional smoke test using temporary files and a loopback HTTP server."""
import base64
import hashlib
import http.client
import json
from pathlib import Path
import tempfile
import threading
import unittest
from start_preview import HOST, PORT, URL, PortUnavailable, create_server


class PreviewTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.package = Path(self.temp.name)
        self.root = self.package / "web"
        self.root.mkdir()
        self.files = {
            "index.html": b"<title>Synthetic review</title>",
            "main.dart.js": b"// synthetic",
            "flutter_bootstrap.js": b"// synthetic bootstrap",
            "sqlite3.wasm": b"wasm fixture",
            "drift_worker.js": b"// synthetic worker",
            "assets/fonts/Roboto.ttf": b"synthetic font",
            "assets/FontManifest.json": b"[]",
        }
        for name, data in self.files.items():
            asset = self.root / name
            asset.parent.mkdir(parents=True, exist_ok=True)
            asset.write_bytes(data)
        digests = {name: "sha256-" + base64.b64encode(hashlib.sha256(data).digest()).decode("ascii")
                   for name, data in self.files.items()}
        (self.root / "inspector-shell.js").write_text("const digestByPath = " + json.dumps(digests) + ";\n")
        (self.root / "SOURCE_COMMIT").write_text("a" * 40)
        (self.package / "sample").mkdir()
        (self.package / "sample/north-bay.iab").write_bytes(b"synthetic outside web")
        (self.root / "unlisted.txt").write_bytes(b"not a release asset")
        self.server = create_server(self.root, port=0)
        self.addCleanup(self.server.server_close)
        self.thread = threading.Thread(target=self.server.serve_forever)
        self.thread.start()
        self.addCleanup(self.thread.join)
        self.addCleanup(self.server.shutdown)

    def request(self, path, method="GET", headers=None):
        with_http = http.client.HTTPConnection(HOST, self.server.server_port, timeout=4)
        try:
            with_http.request(method, path, headers=headers or {})
            response = with_http.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            with_http.close()

    def test_known_assets_and_origin(self):
        self.assertEqual(self.server.server_address[0], "127.0.0.1")
        self.assertEqual(URL, f"http://127.0.0.1:{PORT}/")
        for path, kind in (("/", "text/html; charset=utf-8"), ("/main.dart.js", "application/javascript"),
                           ("/inspector-shell.js", "application/javascript"), ("/sqlite3.wasm", "application/wasm"),
                           ("/assets/fonts/Roboto.ttf", "font/ttf"), ("/assets/FontManifest.json", "application/json"),
                           ("/SOURCE_COMMIT", "text/plain; charset=utf-8")):
            with self.subTest(path=path):
                code, headers, body = self.request(path)
                self.assertEqual(code, 200)
                self.assertEqual(headers["Content-Type"], kind)
                self.assertEqual(headers["Content-Length"], str(len(body)))
                self.assertEqual(headers["Cross-Origin-Opener-Policy"], "same-origin")
                self.assertEqual(headers["Cross-Origin-Embedder-Policy"], "require-corp")
                self.assertEqual(headers["Cross-Origin-Resource-Policy"], "same-origin")
                self.assertEqual(headers["Cache-Control"], "no-store")
                self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(self.request("/")[2], self.files["index.html"])
        self.assertEqual(self.request("/sqlite3.wasm")[2], self.files["sqlite3.wasm"])
        code, head, body = self.request("/", "HEAD")
        self.assertEqual((code, head["Content-Length"], body), (200, str(len(self.files["index.html"])), b""))
        self.assertEqual(self.request("/", headers={"Host": "another.example"})[0], 403)
        self.assertEqual(self.request("/", "POST")[0], 501)

    def test_only_sealed_files_are_served(self):
        for path in ("/missing.js", "/assets/", "/sample/north-bay.iab", "/../sample/north-bay.iab",
                     "/%2e%2e/sample/north-bay.iab", "/unlisted.txt", "/api/health", "/start_preview.py"):
            with self.subTest(path=path):
                code, _, body = self.request(path)
                self.assertEqual(code, 404)
                self.assertNotIn(b"synthetic outside web", body)
                self.assertNotIn(b"Directory listing", body)

    def test_late_link_not_served(self):
        target = self.root / "main.dart.js"
        target.unlink()
        try:
            target.symlink_to(self.package / "sample/north-bay.iab")
        except OSError:
            self.skipTest("Symlinks unavailable on this host")
        code, _, body = self.request("/main.dart.js")
        self.assertEqual(code, 404)
        self.assertNotIn(b"synthetic outside web", body)

    def test_linked_directory_not_served(self):
        font_dir = self.root / "assets/fonts"
        (font_dir / "Roboto.ttf").unlink()
        font_dir.rmdir()
        outside = self.package / "sample"
        (outside / "Roboto.ttf").write_bytes(b"not a release font")
        try:
            font_dir.symlink_to(outside, target_is_directory=True)
        except OSError:
            self.skipTest("Directory symlinks unavailable on this host")
        self.assertEqual(self.request("/assets/fonts/Roboto.ttf")[0], 404)
        with self.assertRaises(ValueError):
            create_server(self.root, port=0)

    def test_port_conflict_and_incomplete_bundle(self):
        with self.assertRaises(PortUnavailable):
            create_server(self.root, self.server.server_port)
        (self.root / "sqlite3.wasm").unlink()
        with self.assertRaises(OSError):
            create_server(self.root, port=0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
