"""Synthetic release-gate tests. Never use an actual release signing key."""
import argparse
import base64
import io
import json
from pathlib import Path
import tempfile
import unittest
import zipfile
from unittest.mock import patch
from contextlib import redirect_stdout

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

import pilot_checks as checks
import publish_release as publish


class PilotChecks(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.public = base64.b64encode(self.key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)).decode("ascii")

    def test_identity_matches_published_anchors(self):
        checks.check_public_identity(checks.SPKI, checks.CERT)
        with self.assertRaisesRegex(ValueError, "Manifest key differs"):
            checks.check_public_identity(self.public, checks.CERT)
        with self.assertRaisesRegex(ValueError, "certificate differs"):
            checks.check_public_identity(checks.SPKI, "a" * 64)

    def test_version_monotonicity(self):
        checks.check_version("1.0.3", 5)
        for version, code in (("1.0.2", 5), ("1.0.3", 4), ("1.0.1", 3), ("1.0.3-beta", 5)):
            with self.subTest(version=version, code=code), self.assertRaises(ValueError):
                checks.check_version(version, code)
        with self.assertRaises(ValueError):
            checks.check_version("1.0.3", 5, previous_name="1.0.3", previous_code=5)

    def test_wrong_manifest_key_cannot_sign(self):
        path = self.root / "synthetic.pem"
        path.write_bytes(self.key.private_bytes(serialization.Encoding.PEM,
                          serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        with self.assertRaisesRegex(ValueError, "not the configured"):
            publish.load_manifest_signer(path, checks.SPKI)
        signer = publish.load_manifest_signer(path, self.public)
        data, signature = self.root / "manifest.json", self.root / "manifest.json.sig"
        data.write_bytes(b'{"synthetic":true}')
        publish.sign_manifest(data, signer, signature)
        proof = base64.b64decode(signature.read_bytes(), validate=True)
        self.key.public_key().verify(proof, data.read_bytes(), ec.ECDSA(hashes.SHA256()))
        with self.assertRaises(InvalidSignature):
            self.key.public_key().verify(proof, data.read_bytes() + b" ", ec.ECDSA(hashes.SHA256()))
        with self.assertRaises(FileExistsError):
            publish.sign_manifest(data, signer, signature)

    def test_secret_define_not_logged(self):
        output = io.StringIO()
        with patch.object(publish.subprocess, "run"), redirect_stdout(output):
            publish.run(["flutter", "--dart-define=INSPECTOR_UPDATE_AUTH_TOKEN=synthetic-secret"])
        self.assertNotIn("synthetic-secret", output.getvalue())

    def test_public_token_or_custom_ca_blocked_before_private_key_read(self):
        pub = self.root / "pub.spki"
        pub.write_text(checks.SPKI, encoding="ascii")
        args = argparse.Namespace(pubkey_spki_file=pub, privkey_pem_file=self.root / "absent.pem",
                                  signing_cert_sha256=checks.CERT,
                                  manifest_url=checks.MANIFEST_URL,
                                  apk_base_url=checks.REPO + "/releases/download/v1.0.3",
                                  allowed_host=checks.HOSTS, min_sdk=24,
                                  auth_token_env="CHANNEL_TOKEN", ca_pem_file=None)
        with patch.object(checks, "require_clean_source"), \
                patch.object(publish, "current_commit", return_value="1" * 40), \
                patch.object(publish, "pubspec_version", return_value=("1.0.3", 5)), \
                patch.object(checks, "fetch_public_baseline") as network, \
                patch.object(publish, "load_manifest_signer") as signing:
            with self.assertRaisesRegex(ValueError, "Never embed"):
                publish.cmd_android_private(args)
            args.auth_token_env = None
            args.ca_pem_file = self.root / "absent-ca.pem"
            with self.assertRaisesRegex(ValueError, "Never embed"):
                publish.cmd_android_private(args)
            network.assert_not_called()
            signing.assert_not_called()

    def test_clean_source_rejects_uncommitted_edits(self):
        with patch.object(checks.subprocess, "check_output", return_value=" M source.dart"):
            with self.assertRaisesRegex(ValueError, "clean commit"):
                checks.require_clean_source()

    def test_bundle_requires_exact_assets_and_verified_manifest(self):
        name, code, commit = "1.0.3", 5, "1" * 40
        names = checks.artifact_names(name, code)
        apk, web, manifest, signature = [self.root / n for n in names]
        apk.write_bytes(b"synthetic APK bytes")
        web.write_bytes(b"synthetic ZIP bytes")
        data = {
            "packageId": checks.PACKAGE, "channel": "private", "minAndroidSdk": 24,
            "versionName": name, "versionCode": code, "commit": commit,
            "apkUrl": checks.REPO + f"/releases/download/v{name}/{apk.name}",
            "sha256": checks.digest(apk), "byteLength": apk.stat().st_size,
            "signingCertSha256": checks.CERT,
        }
        raw = json.dumps(data).encode("utf-8")
        manifest.write_bytes(raw)
        signature.write_bytes(base64.b64encode(self.key.sign(raw, ec.ECDSA(hashes.SHA256()))))
        sums = self.root / "SHA256SUMS.txt"
        sums.write_text(checks.checksums(self.root, names), encoding="ascii")
        verify = lambda: checks.verify_bundle(self.root, name=name, code=code, commit=commit)
        # Mock only the SDK and archive staging steps; signature, identity,
        # asset checksums and strict signed values are checked against real bytes.
        with patch.object(checks, "SPKI", self.public), patch.object(checks, "verify_apk") as apk_verify, \
                patch.object(checks.subprocess, "run") as web_verify:
            verify()
            apk_verify.assert_called_once()
            web_verify.assert_called_once()
            (self.root / "unexpected.aab").touch()
            with self.assertRaisesRegex(ValueError, "exactly"):
                verify()
            (self.root / "unexpected.aab").unlink()
            apk.write_bytes(b"modified APK")
            with self.assertRaisesRegex(ValueError, "checksum inventory"):
                verify()
            sums.write_text(checks.checksums(self.root, names), encoding="ascii")
            with self.assertRaisesRegex(ValueError, "Signed public manifest"):
                verify()
            apk.write_bytes(b"synthetic APK bytes")
            manifest.write_bytes(raw + b" ")
            sums.write_text(checks.checksums(self.root, names), encoding="ascii")
            with self.assertRaises(InvalidSignature):
                verify()

    def test_signed_previous_baseline_rejects_tampering(self):
        m = {"packageId": checks.PACKAGE, "channel": "private", "minAndroidSdk": 24,
             "signingCertSha256": checks.CERT, "versionName": "1.0.2", "versionCode": 4}
        raw = json.dumps(m).encode()
        sig = base64.b64encode(self.key.sign(raw, ec.ECDSA(hashes.SHA256())))
        with patch.object(checks, "SPKI", self.public):
            self.assertEqual(("1.0.2", 4), checks.signed_baseline(raw, sig))
            with self.assertRaises(InvalidSignature):
                checks.signed_baseline(raw + b" ", sig)

    def test_every_compiled_architecture_must_have_the_public_anchor(self):
        apk = self.root / "synthetic.apk"
        signature = f"Signer #1 certificate SHA-256 digest: {checks.CERT}"
        metadata = ("package: name='com.inspectorassistant.inspector_assistant' versionCode='5' "
                    "versionName='1.0.3'\nsdkVersion:'24'\n"
                    "uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'\n")
        def verify():
            with patch.object(checks, "build_tools", return_value=self.root), \
                    patch.object(checks.subprocess, "check_output", side_effect=[signature, metadata]):
                checks.verify_apk(apk, name="1.0.3", code=5, cert=checks.CERT, min_sdk=24,
                                  spki=checks.SPKI, public_pilot=True)
        complete = (checks.SPKI + checks.MANIFEST_URL).encode("ascii")
        with zipfile.ZipFile(apk, "w") as z:
            z.writestr("lib/arm64-v8a/libapp.so", complete)
            z.writestr("lib/x86_64/libapp.so", complete)
        verify()
        with zipfile.ZipFile(apk, "w") as z:
            z.writestr("lib/arm64-v8a/libapp.so", complete)
            z.writestr("lib/x86_64/libapp.so", checks.MANIFEST_URL.encode("ascii"))
        with self.assertRaisesRegex(ValueError, "pinned public channel"):
            verify()

    def test_sdk_output_must_match_signer_package_version_and_permission(self):
        apk = self.root / "synthetic.apk"
        apk.write_bytes(b"APK")
        signature = f"Signer #1 certificate SHA-256 digest: {checks.CERT}"
        metadata = ("package: name='com.inspectorassistant.inspector_assistant' versionCode='5' "
                    "versionName='1.0.3'\nsdkVersion:'24'\n"
                    "uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'\n")
        def verify(output, badging):
            with patch.object(checks, "build_tools", return_value=self.root), \
                    patch.object(checks.subprocess, "check_output", side_effect=[output, badging]):
                checks.verify_apk(apk, name="1.0.3", code=5, cert=checks.CERT, min_sdk=24,
                                  spki=self.public)
        verify(signature, metadata)
        with self.assertRaisesRegex(ValueError, "certificate"):
            verify(signature.replace(checks.CERT, "a" * 64), metadata)
        for invalid in (metadata.replace("versionCode='5'", "versionCode='4'"),
                        metadata.replace("sdkVersion:'24'", "sdkVersion:'23'"),
                        metadata.replace("REQUEST_INSTALL_PACKAGES", "INTERNET")):
            with self.assertRaises(ValueError):
                verify(signature, invalid)


if __name__ == "__main__":
    unittest.main()
