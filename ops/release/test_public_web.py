"""Local archive fixtures only. The end-to-end same-origin replay is separate."""
import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

import public_web


class PublicWeb(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.commit = "1" * 40
        self.flat = self.root / "flat.zip"
        self.output = self.root / "public.zip"
        with zipfile.ZipFile(self.flat, "w") as z:
            payload = {name: b"synthetic" for name in
                       ("index.html", "main.dart.js", "sqlite3.wasm", "drift_worker.js")}
            payload["flutter_bootstrap.js"] = b"/* inspector-release-offline */ true"
            payload["version.json"] = json.dumps({"version": "1.0.3", "build_number": "5"}).encode()
            entries = {n: "sha256-" + base64.b64encode(hashlib.sha256(v).digest()).decode("ascii")
                       for n, v in payload.items()}
            for name, value in payload.items():
                z.writestr(name, value)
            z.writestr("inspector-shell.js", "const digestByPath = " + json.dumps(entries) + ";\n")
            z.writestr("SOURCE_COMMIT", self.commit)
            z.writestr("unused-compiler-output.js", b"must not ship")

    def pack(self):
        public_web.pack(self.flat, "1.0.3", 5, self.commit, self.output)

    def test_pack_preserves_public_entry_structure_and_origin(self):
        self.pack()
        with zipfile.ZipFile(self.output) as z:
            self.assertIn("web/index.html", z.namelist())
            self.assertNotIn("web/unused-compiler-output.js", z.namelist())
            self.assertEqual(z.read("SOURCE_COMMIT"), self.commit.encode("ascii"))
            self.assertEqual(z.read("launch.py"), public_web.launcher_bytes())
            self.assertEqual(z.read("web/SOURCE_COMMIT"), self.commit.encode("ascii"))
            z.extractall(self.root / "extracted")
            self.assertIn(b"http://127.0.0.1:7357/", z.read("START.txt"))
            self.assertIn(b"SAME browser profile", z.read("START.txt"))
        spec = importlib.util.spec_from_file_location("test_generated_launcher",
                self.root / "extracted/launch.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertEqual((module.HOST, module.PORT), ("127.0.0.1", 7357))
        root, assets = module.release_assets(self.root / "extracted/web")
        self.assertEqual(root, (self.root / "extracted/web").resolve())
        self.assertIn("SOURCE_COMMIT", assets)
        (root / "unrelated.txt").write_text("not released")
        self.assertNotIn("unrelated.txt", assets)
        with self.assertRaisesRegex(ValueError, "do not overwrite"):
            self.pack()
        public_web.verify(self.output, "1.0.3", 5, self.commit)

    def test_wrong_version_cannot_publish_archive(self):
        with self.assertRaisesRegex(ValueError, "version differs"):
            public_web.pack(self.flat, "1.0.4", 6, self.commit, self.output)
        self.assertFalse(self.output.exists())

    def test_tampered_sealed_asset_rejected(self):
        self.pack()
        corrupted = self.root / "corrupted.zip"
        with zipfile.ZipFile(self.output) as source, zipfile.ZipFile(corrupted, "w") as out:
            for n in source.namelist():
                out.writestr(n, b"tampered" if n == "web/main.dart.js" else source.read(n))
        with self.assertRaisesRegex(ValueError, "Sealed web asset hash mismatch"):
            public_web.verify(corrupted, "1.0.3", 5, self.commit)

    def test_reviewed_launcher_and_source_receipt_required(self):
        self.pack()
        replacement = self.root / "modified.zip"
        with zipfile.ZipFile(self.output) as source, zipfile.ZipFile(replacement, "w") as out:
            for n in source.namelist():
                out.writestr(n, b"untrusted" if n == "launch.py" else source.read(n))
        with self.assertRaisesRegex(ValueError, "Launcher differs"):
            public_web.verify(replacement, "1.0.3", 5, self.commit)
        with self.assertRaisesRegex(ValueError, "Wrong public web source"):
            public_web.verify(self.output, "1.0.3", 5, "2" * 40)


if __name__ == "__main__":
    unittest.main()
