#!/usr/bin/env python3
"""Unified release automation for Inspector Assistant (web, private Android, Play AAB).

Signing keys live outside source control. Public builds never embed a channel token.
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

# Keep release preflight from dirtying a clean checkout with Python bytecode.
sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps" / "inspector"


def run(cmd, cwd=ROOT, env=None):
    # Command logs must never print an embedded authorization token.
    print("+", " ".join(
        "<redacted dart define>" if str(c).startswith("--dart-define=INSPECTOR_UPDATE_AUTH_TOKEN=")
        else str(c) for c in cmd
    ), flush=True)
    subprocess.run(cmd, cwd=str(cwd), env=env, check=True)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def current_commit() -> str:
    out = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=str(ROOT), text=True).strip()
    if not re.fullmatch(r"[0-9a-f]{40}", out):
        raise SystemExit(f"Unexpected git commit: {out}")
    return out


def pubspec_version() -> tuple[str, int]:
    text = (APP / "pubspec.yaml").read_text(encoding="utf-8")
    m = re.search(r"^version:\s*([^\s+]+)\+(\d+)\s*$", text, re.MULTILINE)
    if not m:
        raise SystemExit("Could not parse version: x.y.z+N from apps/inspector/pubspec.yaml")
    return m.group(1), int(m.group(2))


def load_manifest_signer(priv_key_pem: Path, public_spki: str):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    from pilot_checks import load_public, require

    key = serialization.load_pem_private_key(priv_key_pem.read_bytes(), password=None)
    expected = load_public(public_spki)
    require(isinstance(key, ec.EllipticCurvePrivateKey) and
            isinstance(key.curve, ec.SECP256R1) and
            key.public_key().public_numbers() == expected.public_numbers(),
            "Manifest signing key is not the configured P-256 verification key")
    return key


def sign_manifest(manifest_path: Path, signer, sig_path: Path) -> None:
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec

    raw = manifest_path.read_bytes()
    sig = signer.sign(raw, ec.ECDSA(hashes.SHA256()))
    signer.public_key().verify(sig, raw, ec.ECDSA(hashes.SHA256()))
    with sig_path.open("x", encoding="ascii") as f:
        f.write(base64.b64encode(sig).decode("ascii"))


def cmd_web(args):
    commit = current_commit()
    version_name, version_code = pubspec_version()
    if not args.skip_checks:
        run(["flutter", "pub", "get", "--enforce-lockfile"], cwd=APP)
        run(["dart", "tool/prepare_web.dart"], cwd=APP)
        run(["dart", "format", "--output=none", "--set-exit-if-changed", "lib", "tool", "test"], cwd=APP)
        run(["flutter", "analyze", "--no-pub"], cwd=APP)
        if not args.skip_flutter_test:
            run(["flutter", "test", "--no-pub"], cwd=APP)
    run(
        [
            "flutter", "build", "web", "--no-pub",
            "--no-web-resources-cdn", "--no-wasm-dry-run",
            f"--dart-define=INSPECTOR_VERSION={version_name}+{version_code}",
        ],
        cwd=APP,
    )
    build_dir = APP / "build" / "web"
    run([sys.executable, str(APP / "tool" / "seal_web.py"), str(build_dir)])
    out_zip = Path(args.output).resolve()
    out_zip.parent.mkdir(parents=True, exist_ok=True)
    if out_zip.exists():
        raise SystemExit("Select a new output archive; releases are immutable")
    run([sys.executable, str(ROOT / "ops" / "contabo-preview" / "release.py"), "pack", str(build_dir), commit, str(out_zip)])
    digest = sha256_file(out_zip)
    receipt = {
        "channel": "web",
        "versionName": version_name,
        "versionCode": version_code,
        "commit": commit,
        "archive": str(out_zip),
        "sha256": digest,
        "bytes": out_zip.stat().st_size,
    }
    receipt_path = out_zip.with_suffix(".receipt.json")
    receipt_path.write_text(json.dumps(receipt, indent=2), encoding="utf-8")
    print(json.dumps(receipt, indent=2))
    if args.deploy_host:
        remote_archive = f"/root/inspector-releases/{out_zip.name}"
        ssh_cmd = ["ssh"]
        scp_cmd = ["scp"]
        if args.ssh_key:
            ssh_cmd += ["-i", args.ssh_key]
            scp_cmd += ["-i", args.ssh_key]
        run(ssh_cmd + [args.deploy_host, "mkdir -p /root/inspector-releases /srv/inspector-assistant/releases"])
        run(scp_cmd + [str(out_zip), f"{args.deploy_host}:{remote_archive}"])
        script = (
            f"set -eu; base=/srv/inspector-assistant; "
            f"rel=$(python3 /etc/inspector-assistant/release.py stage {remote_archive} {digest} {commit} $base/releases); "
            f"echo PREVIOUS=$(readlink $base/current 2>/dev/null || echo none); "
            f"ln -s releases/$rel $base/.next-$$; mv -Tf $base/.next-$$ $base/current; "
            f"echo ACTIVE=$rel"
        )
        run(ssh_cmd + [args.deploy_host, script])


def cmd_android_private(args):
    from pilot_checks import (
        HOSTS, MANIFEST_URL, REPO, check_public_identity, check_version,
        fetch_public_baseline, normalized_cert, require, require_clean_source, verify_apk,
    )

    require_clean_source()
    commit = current_commit()
    version_name, version_code = pubspec_version()
    spki = Path(args.pubkey_spki_file).read_text(encoding="ascii").strip()
    cert = normalized_cert(args.signing_cert_sha256)
    manifest_url = urlsplit(args.manifest_url)
    apk_base_url = urlsplit(args.apk_base_url)
    public_pilot = any(url.hostname == "github.com" for url in (manifest_url, apk_base_url))
    require(all(url.scheme == "https" and url.hostname and not url.username and not url.password
                for url in (manifest_url, apk_base_url)),
            "Use HTTPS endpoints without credentials")
    if public_pilot:
        check_public_identity(spki, cert)
        require(args.manifest_url == MANIFEST_URL and
                args.apk_base_url.rstrip("/") == REPO + f"/releases/download/v{version_name}" and
                set(args.allowed_host.split(",")) == set(HOSTS.split(",")),
                "Public pilot must use the existing GitHub release endpoints and redirects")
        require(not args.auth_token_env and not args.ca_pem_file,
                "Never embed an authorization token or custom CA into a public APK")
        require(args.min_sdk == 24, "Public pilot minAndroidSdk must be 24")
        previous_name, previous_code = fetch_public_baseline()
        check_version(version_name, version_code, previous_name=previous_name, previous_code=previous_code)
    signer = load_manifest_signer(Path(args.privkey_pem_file), spki)
    # Avoid command-line/token logging. Dart defines are compiled into the app;
    # they are not secret storage, even when a private operator supplies a token.
    defines = {
        "INSPECTOR_VERSION": f"{version_name}+{version_code}",
        "INSPECTOR_UPDATE_MANIFEST_URL": args.manifest_url,
        "INSPECTOR_UPDATE_ALLOWED_HOST": args.allowed_host,
        "INSPECTOR_UPDATE_PUBKEY_SPKI": spki,
    }
    if args.ca_pem_file:
        defines["INSPECTOR_UPDATE_CA_PEM_B64"] = base64.b64encode(
            Path(args.ca_pem_file).read_bytes()).decode("ascii")
    if args.auth_token_env and os.environ.get(args.auth_token_env):
        defines["INSPECTOR_UPDATE_AUTH_TOKEN"] = os.environ[args.auth_token_env]

    out_dir = Path(args.output_dir).resolve()
    require(not out_dir.exists(), "Select a new output directory; releases are immutable")
    out_dir.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".inspector-android-stage-", dir=out_dir.parent) as work:
        staged = Path(work) / "artifacts"
        staged.mkdir()
        define_file = Path(work) / "defines.json"
        with define_file.open("x", encoding="utf-8") as f:
            define_file.chmod(0o600)
            json.dump(defines, f)
        run(["flutter", "build", "apk", "--flavor", "private", "--release", "--no-pub",
             f"--dart-define-from-file={define_file}"], cwd=APP)
        require_clean_source()
        require(current_commit() == commit, "Source commit changed during Android build")
        built = APP / "build/app/outputs/flutter-apk/app-private-release.apk"
        dest_apk = staged / f"inspector-assistant-private-{version_name}+{version_code}.apk"
        shutil.copy2(built, dest_apk)
        verify_apk(dest_apk, name=version_name, code=version_code, cert=cert,
                   min_sdk=args.min_sdk, spki=spki, public_pilot=public_pilot)
        manifest = {
            "packageId": "com.inspectorassistant.inspector_assistant",
            "channel": "private", "minAndroidSdk": args.min_sdk,
            "versionCode": version_code, "versionName": version_name,
            "apkUrl": f"{args.apk_base_url.rstrip('/')}/{dest_apk.name}",
            "byteLength": dest_apk.stat().st_size, "sha256": sha256_file(dest_apk),
            "signingCertSha256": cert, "releaseNotes": args.release_notes, "commit": commit,
        }
        manifest_path = staged / "manifest.json"
        manifest_path.write_text(json.dumps(manifest, sort_keys=True, separators=(",", ":")),
                                 encoding="utf-8")
        sign_manifest(manifest_path, signer, staged / "manifest.json.sig")
        require(not out_dir.exists(), "Another process created the output directory")
        staged.rename(out_dir)
    print(json.dumps({"artifactDirectory": str(out_dir), **manifest}, indent=2))


def cmd_github_pilot(args):
    from pilot_checks import (
        CERT, HOSTS, MANIFEST_URL, REPO, artifact_names, build_tools, checksums, check_version,
        check_public_identity, fetch_public_baseline, require, require_clean_source, verify_bundle,
    )

    require_clean_source()
    commit = current_commit()
    name, code = pubspec_version()
    public = Path(args.pubkey_spki_file).read_text(encoding="ascii").strip()
    check_public_identity(public, CERT)
    load_manifest_signer(Path(args.privkey_pem_file), public)
    previous = (args.previous_name, args.previous_code)
    require(fetch_public_baseline() == previous, "Latest public signed release changed; re-review version")
    check_version(name, code, previous_name=args.previous_name, previous_code=args.previous_code)
    require(bool(args.release_notes.strip()), "Provide reviewed public release notes")
    build_tools()
    flutter = json.loads(subprocess.check_output(["flutter", "--version", "--machine"], cwd=APP, text=True))
    require(flutter.get("frameworkVersion") == "3.50.3" and
            str(flutter.get("dartSdkVersion", "")).startswith("3.14.3"),
            "Public pilot requires pinned Flutter 3.50.3 / Dart 3.14.3")
    out = Path(args.output_dir).resolve()
    require(not out.exists(), "Select a new output directory; releases are immutable")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".inspector-pilot-stage-", dir=out.parent) as work:
        staged = Path(work) / "assets"
        intermediate_web = Path(work) / "web.zip"
        cmd_web(argparse.Namespace(output=intermediate_web, skip_checks=False,
                                   skip_flutter_test=False, deploy_host=None))
        cmd_android_private(argparse.Namespace(
            output_dir=staged, manifest_url=MANIFEST_URL,
            apk_base_url=REPO + f"/releases/download/v{name}", allowed_host=HOSTS,
            pubkey_spki_file=args.pubkey_spki_file, privkey_pem_file=args.privkey_pem_file,
            signing_cert_sha256=CERT, min_sdk=24, release_notes=args.release_notes,
            auth_token_env=None, ca_pem_file=None,
        ))
        names = artifact_names(name, code)
        run([sys.executable, str(ROOT / "ops/release/public_web.py"), "pack",
             str(intermediate_web), name, str(code), commit, str(staged / names[1])])
        (staged / "SHA256SUMS.txt").write_text(checksums(staged, names), encoding="ascii")
        verify_bundle(staged, name=name, code=code, commit=commit,
                      previous_name=args.previous_name, previous_code=args.previous_code)
        require_clean_source()
        require(current_commit() == commit, "Source commit changed during release")
        require(fetch_public_baseline() == previous, "Latest public signed release changed during build")
        require(not out.exists(), "Another process created the output directory")
        staged.rename(out)
    print(f"Verified pilot staged at {out}. No files were published.")


def cmd_verify_pilot(args):
    from pilot_checks import fetch_public_baseline, require, verify_bundle
    require(fetch_public_baseline() == (args.previous_name, args.previous_code),
            "Public release changed since this candidate was reviewed")
    verify_bundle(Path(args.output_dir), name=args.version_name, code=args.version_code,
                  commit=args.commit, previous_name=args.previous_name,
                  previous_code=args.previous_code)


def cmd_android_play(args):
    commit = current_commit()
    version_name, version_code = pubspec_version()
    out_dir = Path(args.output_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    run(
        [
            "flutter", "build", "appbundle", "--flavor", "play", "--release", "--no-pub",
            f"--dart-define=INSPECTOR_VERSION={version_name}+{version_code}",
        ],
        cwd=APP,
    )
    built = APP / "build" / "app" / "outputs" / "bundle" / "playRelease" / "app-play-release.aab"
    dest_aab = out_dir / f"inspector-assistant-play-{version_name}+{version_code}.aab"
    shutil.copy2(built, dest_aab)
    receipt = {
        "channel": "play",
        "versionName": version_name,
        "versionCode": version_code,
        "commit": commit,
        "aab": str(dest_aab),
        "bytes": dest_aab.stat().st_size,
        "sha256": sha256_file(dest_aab),
    }
    (out_dir / f"play-{version_name}+{version_code}.receipt.json").write_text(
        json.dumps(receipt, indent=2), encoding="utf-8"
    )
    print(json.dumps(receipt, indent=2))


def cmd_rollback_web(args):
    ssh_cmd = ["ssh"]
    if args.ssh_key:
        ssh_cmd += ["-i", args.ssh_key]
    target = args.release
    if not re.fullmatch(r"[0-9a-f]{40}-[0-9a-f]{12}", target):
        raise SystemExit(f"Invalid release folder name: {target}")
    script = (
        f"set -eu; base=/srv/inspector-assistant; "
        f"test -f $base/releases/{target}/web/index.html; "
        f"ln -s releases/{target} $base/.next-$$; mv -Tf $base/.next-$$ $base/current; "
        f"echo ROLLED_BACK_TO=$target"
    )
    run(ssh_cmd + [args.deploy_host, script])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)

    w = sub.add_parser("web")
    w.add_argument("--output", required=True)
    w.add_argument("--skip-checks", action="store_true")
    w.add_argument("--skip-flutter-test", action="store_true")
    w.add_argument("--deploy-host")
    w.add_argument("--ssh-key")
    w.set_defaults(func=cmd_web)

    ap = sub.add_parser("android-private")
    ap.add_argument("--output-dir", required=True)
    ap.add_argument("--manifest-url", required=True)
    ap.add_argument("--apk-base-url", required=True)
    ap.add_argument("--allowed-host", required=True)
    ap.add_argument("--pubkey-spki-file", required=True)
    ap.add_argument("--privkey-pem-file", required=True)
    ap.add_argument("--signing-cert-sha256", required=True)
    ap.add_argument("--ca-pem-file")
    ap.add_argument("--auth-token-env")
    ap.add_argument("--min-sdk", type=int, default=24)
    ap.add_argument("--release-notes", default="")
    ap.set_defaults(func=cmd_android_private)

    pl = sub.add_parser("android-play")
    pl.add_argument("--output-dir", required=True)
    pl.set_defaults(func=cmd_android_play)

    rb = sub.add_parser("rollback-web")
    rb.add_argument("--deploy-host", required=True)
    rb.add_argument("--ssh-key")
    rb.add_argument("--release", required=True)
    rb.set_defaults(func=cmd_rollback_web)

    gh = sub.add_parser("github-pilot")
    gh.add_argument("--output-dir", required=True)
    gh.add_argument("--pubkey-spki-file", required=True)
    gh.add_argument("--privkey-pem-file", required=True)
    gh.add_argument("--release-notes", required=True)
    gh.add_argument("--previous-name", required=True)
    gh.add_argument("--previous-code", type=int, required=True)
    gh.set_defaults(func=cmd_github_pilot)

    verify = sub.add_parser("verify-pilot")
    verify.add_argument("--output-dir", required=True)
    verify.add_argument("--version-name", required=True)
    verify.add_argument("--version-code", type=int, required=True)
    verify.add_argument("--commit", required=True)
    verify.add_argument("--previous-name", required=True)
    verify.add_argument("--previous-code", type=int, required=True)
    verify.set_defaults(func=cmd_verify_pilot)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
