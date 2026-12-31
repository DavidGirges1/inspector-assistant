"""Synthetic, isolated tests; never contact GitHub, production, or a real inspector."""
import base64
from contextlib import redirect_stdout
import fcntl
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import iphone_pilot as pilot


class Pilot(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.tmp = Path(t.name)
        self.inbox = self.tmp / "inbox"
        self.inbox.mkdir()
        self.base = self.tmp / "site"
        (self.base / "releases").mkdir(parents=True)
        self.sha = "1" * 40

    def bundle(self, sha, *, corrupt=False, missing=False):
        target = self.inbox / sha
        target.mkdir()
        files = {name: sha.encode() for name in ("index.html", "main.dart.js", "sqlite3.wasm",
                 "drift_worker.js", "manifest.json", "local-files.js")}
        files["version.json"] = b'{"version":"1.0.3","build_number":"5"}'
        files["flutter_bootstrap.js"] = b"/* inspector-release-offline */ true"
        if missing:
            del files["local-files.js"]
        entries = {k: "sha256-" + base64.b64encode(hashlib.sha256(v).digest()).decode() for k,v in files.items()}
        files["inspector-shell.js"] = ("const digestByPath = " + json.dumps(entries) + ";\n").encode()
        files["SOURCE_COMMIT"] = sha.encode()
        files["never-copy-this.txt"] = b"synthetic, excluded from webroot"
        if corrupt:
            files["main.dart.js"] += b"changed after seal"
        archive = target / "web.zip"
        with zipfile.ZipFile(archive, "x") as z:
            for k,v in files.items():
                z.writestr(k, v)
        (target / "web.receipt.json").write_text(json.dumps({"channel":"web", "commit":sha, "versionName":"1.0.3",
            "versionCode":5, "bytes":archive.stat().st_size, "sha256":pilot.public_web.sha(archive)}))
        return target

    def publish(self):
        with redirect_stdout(io.StringIO()):
            return pilot.promote(self.inbox, self.base, "https://pilot.example", self.tmp / "unused")

    def test_gate_on_home_alone_cannot_pass_privacy_probe(self):
        host = "https://pilot.example"
        def routed_curl(cmd):
            self.assertNotIn("--netrc-file", cmd)
            return b"200" if cmd[-1] == host + "/main.dart.js" else b"401"
        with patch.object(subprocess, "check_output", side_effect=routed_curl) as curl:
            with self.assertRaisesRegex(ValueError, "Ungated pilot resource: /main[.]dart[.]js"):
                pilot.smoke(host, self.tmp / "not-read", self.tmp / "not-read")
            self.assertEqual(curl.call_count, 2)

    def test_shared_build_slot_defers_without_stealing_or_creating_a_lock(self):
        path = self.tmp / "shared"
        with self.assertRaises(FileNotFoundError), pilot.shared_slot(str(path)):
            self.fail("A missing host lock must fail closed")
        with path.open("x") as other_build:
            fcntl.flock(other_build, fcntl.LOCK_EX)
            with pilot.shared_slot(str(path)) as available:
                self.assertFalse(available)
        with pilot.shared_slot(str(path)) as available:
            self.assertTrue(available)
        with pilot.shared_slot(None) as manual:
            self.assertTrue(manual)

    def test_local_git_push_poll_is_exact_deduplicated_and_web_only(self):
        # A tiny fixture replaces only the expensive Flutter build. Real fetch, checkout,
        # ref comparisons, process invocation, immutable inbox and once-per-SHA scheduling run.
        src = self.tmp / "repo"
        src.mkdir()
        pilot.git("init", "-q", "-b", "main", cwd=src)
        script = src / "ops/release/publish_release.py"
        script.parent.mkdir(parents=True)
        script.write_text("""import sys
from pathlib import Path
assert sys.argv[1:3] == ['web', '--output'] and len(sys.argv)==4
out=Path(sys.argv[3]); out.write_bytes(b'synthetic')
out.with_suffix('.receipt.json').write_text('{}')
""")
        def commit():
            pilot.git("add", ".", cwd=src)
            pilot.git("-c","user.email=qa@example.test","-c","user.name=QA","commit","-qm","synthetic",cwd=src)
            return pilot.git("rev-parse","HEAD",cwd=src)
        head1 = commit()
        with patch.object(pilot, "REMOTE", str(src)):
            pilot.ready(self.inbox)
            inode = (self.inbox / head1 / "web.zip").stat().st_ino
            pilot.ready(self.inbox)
            self.assertEqual((self.inbox / head1 / "web.zip").stat().st_ino, inode)
            script.write_text("raise SystemExit(7)")
            failed = commit()
            with self.assertRaises(subprocess.CalledProcessError):
                pilot.ready(self.inbox)
            self.assertTrue((self.inbox / ("failed-" + failed)).is_file())
            self.assertFalse((self.inbox / failed).exists())
            pilot.ready(self.inbox)
        self.assertFalse((self.base / "current").exists())

    def test_atomic_allowlist_and_ref_drift(self):
        self.bundle(self.sha)
        with patch.object(pilot,"approved",side_effect=[self.sha,"2"*40]), patch.object(pilot,"smoke") as smoke:
            self.publish()
            smoke.assert_not_called()
        self.assertIsNone(pilot.active(self.base))
        with patch.object(pilot,"approved",return_value=self.sha), patch.object(pilot,"smoke") as smoke:
            self.publish()
            self.publish()
            self.assertEqual(smoke.call_count, 1)
        current = self.base / "current/web"
        self.assertEqual((current / "SOURCE_COMMIT").read_text(),self.sha)
        self.assertTrue((current / "local-files.js").is_file())
        self.assertFalse((current / "never-copy-this.txt").exists())
        self.assertFalse((current / "web.zip").exists())

    def test_failed_probe_rolls_back_and_suspends_until_review(self):
        self.bundle(self.sha)
        with patch.object(pilot,"approved",return_value=self.sha), patch.object(pilot,"smoke"):
            self.publish()
        old = pilot.active(self.base)
        nextsha = "2"*40
        self.bundle(nextsha)
        with patch.object(pilot,"approved",return_value=nextsha), patch.object(pilot,"smoke",side_effect=ValueError("HTTP mismatch")):
            with self.assertRaisesRegex(ValueError,"HTTP mismatch"): self.publish()
            self.publish()
        self.assertEqual(pilot.active(self.base), old)
        self.assertTrue((self.base/"HOLD").is_file())

    def test_first_probe_failure_unpublishes(self):
        self.bundle(self.sha)
        with patch.object(pilot,"approved",return_value=self.sha), patch.object(pilot,"smoke",side_effect=ValueError("bad first run")):
            with self.assertRaises(ValueError): self.publish()
        self.assertIsNone(pilot.active(self.base))
        self.assertTrue((self.base/"HOLD").is_file())

    def test_invalid_seal_or_missing_helper_cannot_promote(self):
        for sha, args in [(self.sha,{"corrupt":True}),("2"*40,{"missing":True})]:
            self.bundle(sha, **args)
            with patch.object(pilot,"approved",return_value=sha), patch.object(pilot,"smoke") as smoke:
                with self.assertRaises(ValueError): self.publish()
                smoke.assert_not_called()
            self.assertIsNone(pilot.active(self.base))

    def test_receipt_digest_scope_and_local_links(self):
        target=self.bundle(self.sha)
        archive=target/"web.zip"
        with archive.open("ab") as f: f.write(b"corruption")
        with self.assertRaises(ValueError): pilot.stage(self.inbox,self.base,self.sha)
        receipt=target/"web.receipt.json"
        receipt.rename(self.tmp/"receipt")
        receipt.symlink_to(self.tmp/"receipt")
        with self.assertRaises(OSError): pilot.stage(self.inbox,self.base,self.sha)
        self.assertIsNone(pilot.active(self.base))


if __name__ == "__main__":
    unittest.main()
