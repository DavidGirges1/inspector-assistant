"""Fail-closed checks for the existing public Android pilot identity.

No private signing key is needed to verify a staged or downloaded release.
The fixed public trust anchors were recovered from, and verified against,
the published v1.0.2+4 APK and its signed manifest (29 Dec 2026).
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

REPO = "https://github.com/DavidGirges1/inspector-assistant"
MANIFEST_URL = REPO + "/releases/latest/download/manifest.json"
HOSTS = "github.com,objects.githubusercontent.com,release-assets.githubusercontent.com,raw.githubusercontent.com"
PACKAGE = "com.inspectorassistant.inspector_assistant"
CERT = "794e8330558e85b92a21b97dfbe17de577d797106abd3f227a2ed806a719caaf"
SPKI = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEzn2a29zpl0La402pOJTugxpGXS5Nh5DgDEq7CKIA13rjEJaej8XKkLQ0RbNbcn3yVNvitgRwr2Ogxf/UNvSO9g=="
FLOOR_CODE = 4
FLOOR_NAME = (1, 0, 2)
MAX_APK = 512 * 1024 * 1024
ROOT = Path(__file__).resolve().parents[2]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def normalized_cert(value):
    value = re.sub(r"[\s:]", "", value).lower()
    require(re.fullmatch(r"[0-9a-f]{64}", value), "Expected a SHA-256 certificate fingerprint")
    return value


def load_public(spki):
    public = serialization.load_der_public_key(base64.b64decode(spki.strip(), validate=True))
    require(isinstance(public, ec.EllipticCurvePublicKey) and
            isinstance(public.curve, ec.SECP256R1), "Expected a P-256 manifest verification key")
    return public


def check_public_identity(spki, cert):
    public = load_public(spki)
    expected = load_public(SPKI)
    require(public.public_numbers() == expected.public_numbers(),
            "Manifest key differs from the installed public pilot")
    require(normalized_cert(cert) == CERT, "APK certificate differs from the installed public pilot")


def semver(name):
    require(re.fullmatch(r"\d+\.\d+\.\d+", name), "Public release needs a stable x.y.z version")
    return tuple(map(int, name.split(".")))


def signed_baseline(raw, signature):
    """Use the installed manifest key, not untrusted release-page labels."""
    load_public(SPKI).verify(base64.b64decode(signature.strip(), validate=True),
                            raw, ec.ECDSA(hashes.SHA256()))
    m = json.loads(raw)
    require(isinstance(m, dict) and m.get("packageId") == PACKAGE and
            m.get("channel") == "private" and m.get("signingCertSha256") == CERT and
            m.get("minAndroidSdk") == 24, "Latest public manifest has unexpected identity")
    name, code = m.get("versionName"), m.get("versionCode")
    require(isinstance(name, str) and semver(name) >= FLOOR_NAME and
            type(code) is int and FLOOR_CODE <= code <= 2100000000,
            "Latest public manifest contains an invalid version")
    return name, code


class _PilotRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        url = urlsplit(newurl)
        require(url.scheme == "https" and url.hostname in HOSTS.split(",") and
                url.port in (443, None) and not url.username and not url.password,
                "Unexpected public update redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch_public_baseline():
    """Fail closed if the two latest-release objects cannot be verified together."""
    opener = build_opener(_PilotRedirects())
    def read(url, limit):
        with opener.open(Request(url, headers={"User-Agent": "InspectorReleaseVerifier",
                                               "Cache-Control": "no-cache"}), timeout=30) as r:
            data = r.read(limit + 1)
        require(0 < len(data) <= limit, "Public update metadata outside safe bounds")
        return data
    return signed_baseline(read(MANIFEST_URL, 65536), read(MANIFEST_URL + ".sig", 512))


def check_version(name, code, *, previous_name="1.0.2", previous_code=FLOOR_CODE):
    require(type(code) is int and 0 < code <= 2100000000, "Invalid Android versionCode")
    require(semver(name) > max(FLOOR_NAME, semver(previous_name)) and
            code > max(FLOOR_CODE, previous_code),
            "Public release must advance both version name and Android versionCode")


def require_clean_source(root=ROOT):
    status = subprocess.check_output(
        ["git", "status", "--porcelain", "--untracked-files=all"], cwd=root, text=True
    )
    require(not status.strip(), "Release requires a clean commit; commit reviewed source first")


def build_tools():
    root = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME")
    require(root, "ANDROID_SDK_ROOT or ANDROID_HOME must identify the installed Android SDK")
    paths = [p for p in (Path(root) / "build-tools").glob("*")
             if re.fullmatch(r"\d+\.\d+\.\d+", p.name)
             and (p / "apksigner").is_file() and (p / "aapt").is_file()]
    require(paths, "Android build-tools with apksigner and aapt are required")
    return max(paths, key=lambda p: tuple(map(int, p.name.split("."))))


def verify_apk(apk, *, name, code, cert, min_sdk, spki, public_pilot=False):
    require(0 < apk.stat().st_size <= MAX_APK, "APK exceeds the updater's file limit")
    tools = build_tools()
    signature = subprocess.check_output(
        [str(tools / "apksigner"), "verify", "--verbose", "--print-certs", str(apk)],
        text=True,
    )
    signers = re.findall(r"Signer #\d+ certificate SHA-256 digest:\s*([a-fA-F0-9]+)", signature)
    require(len(signers) == 1 and normalized_cert(signers[0]) == normalized_cert(cert),
            "Signed APK does not match the release certificate")
    badging = subprocess.check_output([str(tools / "aapt"), "dump", "badging", str(apk)], text=True)
    package = re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging, re.M)
    require(package and package.groups() == (PACKAGE, str(code), name),
            "APK package/version does not match the release")
    sdk = re.search(r"^sdkVersion:'(\d+)'", badging, re.M)
    require(sdk and int(sdk[1]) == min_sdk, "Manifest minAndroidSdk differs from the APK")
    require("uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'" in badging,
            "APK does not contain the private install permission")
    if public_pilot:
        # Check all shipped Dart AOT architectures for the pinned key and endpoint.
        with zipfile.ZipFile(apk) as bundle:
            libraries = [n for n in bundle.namelist() if re.fullmatch(r"lib/[^/]+/libapp\.so", n)]
            require(bool(libraries), "APK has no compiled Flutter app")
            for path in libraries:
                require(0 < bundle.getinfo(path).file_size <= MAX_APK, "Oversized app library")
                compiled = bundle.read(path)
                require(spki.strip().encode("ascii") in compiled and
                        MANIFEST_URL.encode("ascii") in compiled,
                        f"APK {path} does not contain the pinned public channel")


def artifact_names(name, code):
    version = f"{name}+{code}"
    return [f"inspector-assistant-private-{version}.apk", f"inspector-assistant-web-{version}.zip",
            "manifest.json", "manifest.json.sig"]


def checksums(assets, names):
    return "".join(f"{digest(assets / n)}  {n}\n" for n in names)


def verify_bundle(assets, *, name, code, commit, previous_name="1.0.2", previous_code=4):
    """Verify exactly the four downloadable assets plus their checksum inventory."""
    check_version(name, code, previous_name=previous_name, previous_code=previous_code)
    require(re.fullmatch(r"[a-f0-9]{40}", commit), "Expected a full tested commit SHA")
    names = artifact_names(name, code)
    expected = set(names + ["SHA256SUMS.txt"])
    require({p.name for p in assets.iterdir()} == expected,
            "Pilot must contain exactly the APK, web ZIP, manifest, signature and checksum inventory")
    require(all(p.is_file() and not p.is_symlink() for p in assets.iterdir()),
            "Only regular release files are supported")
    require((assets / "SHA256SUMS.txt").read_text(encoding="ascii") == checksums(assets, names),
            "Release checksum inventory differs from its actual assets")
    require(0 < (assets / "manifest.json").stat().st_size <= 65536 and
            0 < (assets / "manifest.json.sig").stat().st_size <= 512,
            "Release metadata exceeds safe bounds")
    raw = (assets / "manifest.json").read_bytes()
    signature = base64.b64decode((assets / "manifest.json.sig").read_text(encoding="ascii").strip(),
                                 validate=True)
    load_public(SPKI).verify(signature, raw, ec.ECDSA(hashes.SHA256()))
    data = json.loads(raw)
    apk = assets / names[0]
    web = assets / names[1]
    required = {
        "packageId": PACKAGE, "channel": "private", "versionCode": code, "versionName": name,
        "minAndroidSdk": 24, "apkUrl": REPO + f"/releases/download/v{name}/{apk.name}",
        "byteLength": apk.stat().st_size, "sha256": digest(apk),
        "signingCertSha256": CERT, "commit": commit,
    }
    require(type(data) is dict and all(type(data.get(k)) is type(v) and data[k] == v
                                       for k, v in required.items()),
            "Signed public manifest disagrees with tested source or release assets")
    verify_apk(apk, name=name, code=code, cert=CERT, min_sdk=24, spki=SPKI, public_pilot=True)
    subprocess.run([sys.executable, str(ROOT / "ops/release/public_web.py"),
                    "verify", str(web), name, str(code), commit], check=True)
    print(f"Verified public release v{name}+{code}: exact signed manifest, APK and web package")
