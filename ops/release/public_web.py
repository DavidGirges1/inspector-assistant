#!/usr/bin/env python3
"""Build/verify the downloadable web pilot, preserving the original localhost origin.

The input flat web ZIP is the separately validated private Contabo package.
Do not deploy this launcher ZIP on the VPS; the loopback deployment packer
uses a distinct format.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PREVIEW_LAUNCHER = ROOT / "apps/inspector/tool/private_preview/start_preview.py"
STATIC_PACKER = ROOT / "ops/contabo-preview/release.py"
MAX_BYTES = 512 * 1024 * 1024
MAX_FILES = 12000


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def launcher_bytes():
    """Reuse the exact tested allowlisted preview server, at the public origin."""
    source = PREVIEW_LAUNCHER.read_text(encoding="utf-8")
    replacements = (
        ('HOST, PORT = "127.0.0.1", 17357', 'HOST, PORT = "127.0.0.1", 7357'),
        ('import json\n', 'import argparse\nimport json\nimport webbrowser\n'),
        ('def main():\n    root =', 'def main():\n'
         '    parser = argparse.ArgumentParser(description="Inspector Assistant offline web pilot")\n'
         '    parser.add_argument("--no-browser", action="store_true")\n'
         '    args = parser.parse_args()\n'
         '    root ='),
        ('Inspector Assistant | Private engineering review', 'Inspector Assistant | Offline web pilot'),
        ('    with server:\n        try:', '    with server:\n'
         '        if not args.no_browser:\n'
         '            webbrowser.open(URL)\n'
         '        try:'),
    )
    for old, new in replacements:
        require(source.count(old) == 1, "Review launcher changed; re-check public launcher adaptation")
        source = source.replace(old, new)
    return source.encode("utf-8")


def instructions(name, code):
    return f"""Inspector Assistant v{name}+{code} | Offline Web Pilot

1. Back up each existing inspection to a separate .iab file. Keep the old release.
2. Stop the previous Inspector launcher (Ctrl+C). Extract this ZIP into a new directory.
3. Run:
     Windows:       py launch.py
     macOS / Linux: python3 launch.py
4. Open http://127.0.0.1:7357/ in the SAME browser profile and origin as before.
   Do not switch to localhost, another port or another browser profile.
5. Save any active work. When notified of a prepared update, close every Inspector
   tab/window and reopen the same address. Wait for Offline ready.
6. Confirm your existing notes and photos are present before relying on the new release.
7. .iab backups are unencrypted and include original photo metadata.
   PDF/DOCX exports cannot restore an inspection.

The local web launcher has no account, cloud backup, or remote installer.
Obtain a verified new ZIP from the official release channel for updates.
Use synthetic inspections only until field acceptance is complete.
"""


def stage_flat(flat, commit, dest):
    require(re.fullmatch(r"[0-9a-f]{40}", commit), "Expected full source commit")
    subprocess.run([sys.executable, str(STATIC_PACKER), "stage",
                    str(flat), sha(flat), commit, str(dest)], check=True)
    return dest / f"{commit}-{sha(flat)[:12]}" / "web"


def validate_version(root, name, code):
    version = json.loads((root / "version.json").read_text(encoding="utf-8"))
    require(version.get("version") == name and str(version.get("build_number")) == str(code),
            "Web build version differs from the release")
    require("/* inspector-release-offline */ true" in (root / "flutter_bootstrap.js").read_text(encoding="utf-8"),
            "Web build is not sealed for offline use")


def sealed_assets(root, name, code, commit):
    validate_version(root, name, code)
    (root / "SOURCE_COMMIT").write_text(commit, encoding="ascii")
    # Share the tested path validation and exact worker allowlist used by the
    # generated launcher. Rehash here independently before shipping any bytes.
    launch = runpy.run_path(str(PREVIEW_LAUNCHER))
    verified_root, allowed = launch["release_assets"](root)
    shell = (verified_root / "inspector-shell.js").read_text(encoding="utf-8")
    entries = json.loads(re.search(r"^const digestByPath = (\{[^\n]*\});\s*$", shell, re.M)[1])
    for rel, expected in entries.items():
        with launch["safe_file"](verified_root, rel).open("rb") as f:
            actual = "sha256-" + base64.b64encode(hashlib.file_digest(f, "sha256").digest()).decode("ascii")
        require(actual == expected, f"Sealed web asset hash mismatch: {rel}")
    return allowed


def pack(flat, name, code, commit, output):
    require(not output.exists(), "Choose a new public ZIP; do not overwrite releases")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".inspector-public-web-", dir=output.parent) as stage:
        root = Path(stage)
        web = stage_flat(flat, commit, root)
        allowed = sealed_assets(web, name, code, commit)
        candidate = root / "public.zip"
        with zipfile.ZipFile(candidate, "x", zipfile.ZIP_DEFLATED, compresslevel=3) as z:
            z.writestr("launch.py", launcher_bytes())
            z.writestr("START.txt", instructions(name, code))
            z.writestr("SOURCE_COMMIT", commit)
            z.writestr("web/SOURCE_COMMIT", commit)
            for rel in sorted(allowed - {"SOURCE_COMMIT"}):
                z.write(web / rel, "web/" + rel)
        verify(candidate, name, code, commit)
        require(not output.exists(), "Another process created the output archive")
        candidate.rename(output)


def verify(archive, name, code, commit):
    # Rebuild only the static subdirectory into the existing strict staging
    # format; never extract unreviewed launchers or archive paths to a filesystem.
    with tempfile.TemporaryDirectory(prefix="inspector-verify-public-web-") as tmp:
        tmp = Path(tmp)
        flat = tmp / "flat.zip"
        stage = tmp / "stage"
        stage.mkdir()
        with zipfile.ZipFile(archive) as z:
            entries = z.infolist()
            names = {e.filename for e in entries}
            require(len(entries) == len(names) and len(entries) <= MAX_FILES + 4 and
                    sum(e.file_size for e in entries) <= MAX_BYTES + 16384,
                    "Duplicate or oversized public web package")
            require({"launch.py", "START.txt", "SOURCE_COMMIT", "web/SOURCE_COMMIT"} <= names,
                    "Public web launcher, instructions or source receipt missing")
            require(all(not e.is_dir() and not (e.flag_bits & 1) and
                        stat.S_IFMT(e.external_attr >> 16) in (0, stat.S_IFREG)
                        for e in entries), "Invalid archive entry")
            launcher = launcher_bytes()
            require(z.getinfo("launch.py").file_size == len(launcher) and
                    z.read("launch.py") == launcher, "Launcher differs from reviewed source")
            guide = instructions(name, code).encode("utf-8")
            require(z.getinfo("START.txt").file_size == len(guide) and
                    z.read("START.txt") == guide, "Public web start guide is inconsistent")
            for receipt in ("SOURCE_COMMIT", "web/SOURCE_COMMIT"):
                require(z.getinfo(receipt).file_size == 40 and
                        z.read(receipt) == commit.encode("ascii"), "Wrong public web source")
            with zipfile.ZipFile(flat, "x", zipfile.ZIP_DEFLATED, compresslevel=1) as dest:
                dest.writestr("SOURCE_COMMIT", commit)
                for e in entries:
                    if e.filename in ("launch.py", "START.txt", "SOURCE_COMMIT", "web/SOURCE_COMMIT"):
                        continue
                    require(e.filename.startswith("web/"), "Unexpected non-web entry")
                    # Preserve the raw relative path for the strict static packer to reject.
                    with z.open(e) as source, dest.open(e.filename[4:], "w") as target:
                        shutil.copyfileobj(source, target, 1024 * 1024)
        web = stage_flat(flat, commit, stage)
        allowed = sealed_assets(web, name, code, commit)
        require(names == {"launch.py", "START.txt", "SOURCE_COMMIT"} |
                {"web/" + rel for rel in allowed},
                "Public ZIP contains files outside the sealed allowlist")
    print(f"Verified public web v{name}+{code}: localhost 127.0.0.1:7357, sealed source {commit}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="action", required=True)
    for action in ("pack", "verify"):
        a = sub.add_parser(action)
        a.add_argument("archive", type=Path)
        a.add_argument("name")
        a.add_argument("code", type=int)
        a.add_argument("commit")
        if action == "pack":
            a.add_argument("output", type=Path)
    args = p.parse_args()
    if args.action == "pack":
        pack(args.archive, args.name, args.code, args.commit, args.output)
    else:
        verify(args.archive, args.name, args.code, args.commit)


if __name__ == "__main__":
    main()
