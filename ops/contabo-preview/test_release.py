"""Test packaging and rollback boundaries with tiny synthetic files, not a Flutter build."""
from contextlib import redirect_stdout
import io
from pathlib import Path
import tempfile
import unittest
import zipfile

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.build = self.root / "build"
        self.build.mkdir()
        for name in release.REQUIRED:
            (self.build / name).write_bytes(f"synthetic {name}".encode())
        self.zip = self.root / "release.zip"
        self.releases = self.root / "releases"
        self.releases.mkdir()
        self.commit = "a" * 40

    def pack(self):
        with redirect_stdout(io.StringIO()):
            release.pack(self.build, self.commit, self.zip)
        return release.digest(self.zip)

    def stage(self, sha, commit=None):
        output = io.StringIO()
        with redirect_stdout(output):
            release.stage(self.zip, sha, commit or self.commit, self.releases)
        return self.releases / output.getvalue().strip()

    def test_roundtrip_stages_bytes_but_never_activates(self):
        (self.build / "assets").mkdir()
        photo = self.build / "assets/sample.png"
        photo.write_bytes(b"synthetic pixels")
        for name in ["drift_worker.js.map", "drift_worker.js.deps", ".last_build_id"]:
            (self.build / name).write_text("compiler metadata")
        target = self.stage(self.pack())
        self.assertEqual((target / "web/assets/sample.png").read_bytes(), photo.read_bytes())
        self.assertEqual(sorted(p.name for p in (target / "web").iterdir()), sorted(release.REQUIRED | {"assets"}))
        self.assertFalse((self.root / "current").exists())

    def test_incomplete_flutter_build_rejected(self):
        (self.build / "sqlite3.wasm").unlink()
        with self.assertRaisesRegex(ValueError, "Missing required"):
            self.pack()
        self.assertFalse(self.zip.exists())

    def test_private_extra_file_rejected(self):
        (self.build / ".env").touch()
        with self.assertRaisesRegex(ValueError, "Not a deployable"):
            self.pack()

    def test_link_is_not_a_static_build_file(self):
        (self.build / "linked_asset").symlink_to("index.html")
        with self.assertRaisesRegex(ValueError, "Only plain"):
            self.pack()

    def test_unexpected_checksum_or_commit_leaves_no_release(self):
        sha = self.pack()
        with self.assertRaisesRegex(ValueError, "SHA256"):
            self.stage("0" * 64)
        with self.assertRaisesRegex(ValueError, "different source"):
            self.stage(sha, "b" * 40)
        self.assertEqual(list(self.releases.iterdir()), [])

    def test_existing_immutable_release_not_replaced(self):
        sha = self.pack()
        target = self.stage(sha)
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.stage(sha)
        self.assertTrue((target / "web/index.html").is_file())

    def test_foreign_archive_without_marker_is_not_staged(self):
        with zipfile.ZipFile(self.zip, "x") as z:
            z.writestr("index.html", "static")
        with self.assertRaises(KeyError):
            self.stage(release.digest(self.zip))
        self.assertEqual(list(self.releases.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
