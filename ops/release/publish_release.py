#!/usr/bin/env python3
"""Unified release automation for Inspector Assistant (web, private Android, Play AAB).

Never embeds or prints secrets. Signing material lives outside source control.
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

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "apps" / "inspector"


def run(cmd, cwd=ROOT, env=None):
    print("+", " ".join(str(c) for c in cmd), flush=True)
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


def sign_manifest(manifest_path: Path, priv_key_pem: Path, sig_path: Path) -> None:
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    key = serialization.load_pem_private_key(priv_key_pem.read_bytes(), password=None)
    sig = key.sign(manifest_path.read_bytes(), ec.ECDSA(hashes.SHA256()))
    sig_path.write_text(base64.b64encode(sig).decode("ascii"), encoding="ascii")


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
        out_zip.unlink()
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
    commit = current_commit()
    version_name, version_code = pubspec_version()
    out_dir = Path(args.output_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    defines = [
        f"--dart-define=INSPECTOR_VERSION={version_name}+{version_code}",
        f"--dart-define=INSPECTOR_UPDATE_MANIFEST_URL={args.manifest_url}",
        f"--dart-define=INSPECTOR_UPDATE_ALLOWED_HOST={args.allowed_host}",
        f"--dart-define=INSPECTOR_UPDATE_PUBKEY_SPKI={Path(args.pubkey_spki_file).read_text(encoding='ascii').strip()}",
    ]
    if args.ca_pem_file:
        defines.append(
            f"--dart-define=INSPECTOR_UPDATE_CA_PEM={Path(args.ca_pem_file).read_text(encoding='utf-8')}"
        )
    if args.auth_token_env and os.environ.get(args.auth_token_env):
        defines.append(
            f"--dart-define=INSPECTOR_UPDATE_AUTH_TOKEN={os.environ[args.auth_token_env]}"
        )
    env = os.environ.copy()
    run(
        ["flutter", "build", "apk", "--flavor", "private", "--release", "--no-pub", *defines],
        cwd=APP,
        env=env,
    )
    built = APP / "build" / "app" / "outputs" / "flutter-apk" / "app-private-release.apk"
    dest_apk = out_dir / f"inspector-assistant-private-{version_name}+{version_code}.apk"
    shutil.copy2(built, dest_apk)
    apk_sha = sha256_file(dest_apk)
    manifest = {
        "packageId": "com.inspectorassistant.inspector_assistant",
        "channel": "private",
        "minAndroidSdk": args.min_sdk,
        "versionCode": version_code,
        "versionName": version_name,
        "apkUrl": f"{args.apk_base_url.rstrip('/')}/{dest_apk.name}",
        "byteLength": dest_apk.stat().st_size,
        "sha256": apk_sha,
        "signingCertSha256": args.signing_cert_sha256.replace(":", "").lower(),
        "releaseNotes": args.release_notes,
        "commit": commit,
    }
    manifest_path = out_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, sort_keys=True, separators=(",", ":")), encoding="utf-8")
    sig_path = out_dir / "manifest.json.sig"
    sign_manifest(manifest_path, Path(args.privkey_pem_file), sig_path)
    print(json.dumps({"apk": str(dest_apk), "manifest": str(manifest_path), "sig": str(sig_path), **manifest}, indent=2))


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

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
