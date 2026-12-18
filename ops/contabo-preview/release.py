#!/usr/bin/env python3
"""Pack or stage a verified synthetic-only Flutter web release. Never activates it."""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import tempfile
import zipfile

REQUIRED = {"index.html", "flutter_bootstrap.js", "main.dart.js", "inspector-shell.js", "sqlite3.wasm", "drift_worker.js"}
MAX_FILES, MAX_BYTES = 12000, 512 * 1024 * 1024
META = "SOURCE_COMMIT"


def digest(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def check_name(name):
    path = PurePosixPath(name)
    if (not name or str(path) != name or name.startswith("/")
            or "\\" in name or ":" in name or any(ord(c) < 32 for c in name)
            or any(p.startswith(".") for p in path.parts)
            or path.name.lower().endswith((".map", ".deps", ".pem", ".key", ".p12", ".pfx"))
            or path.name == META):
        raise ValueError(f"Not a deployable web asset: {name!r}")
    return path


def check_commit(value):
    if not re.fullmatch(r"[0-9a-f]{40}", value):
        raise ValueError("Expected the full, lowercase source commit SHA")
    return value


def check_bundle(names, size):
    if not REQUIRED <= names:
        raise ValueError(f"Missing required Flutter files: {sorted(REQUIRED - names)}")
    if len(names) > MAX_FILES or size > MAX_BYTES:
        raise ValueError("Static preview exceeds the release safety limit")


def pack(source, commit, archive):
    check_commit(commit)
    source = source.resolve(strict=True)
    archive = archive.resolve()
    if archive == source or source in archive.parents:
        raise ValueError("Keep the archive outside the build directory")
    files = {}
    for f in sorted(source.rglob("*")):
        mode = f.lstat().st_mode
        name = f.relative_to(source).as_posix()
        if stat.S_ISLNK(mode) or not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
            raise ValueError(f"Only plain build files allowed: {name!r}")
        if stat.S_ISREG(mode) and (name == ".last_build_id" or f.name.lower().endswith((".map", ".deps"))):
            continue  # compiler diagnostics, not runtime assets
        check_name(name)
        if stat.S_ISREG(mode):
            files[name] = f
    check_bundle(set(files), sum(p.stat().st_size for p in files.values()))
    with zipfile.ZipFile(archive, "x", zipfile.ZIP_DEFLATED, compresslevel=3) as bundle:
        bundle.writestr(META, commit)
        for name, f in files.items():
            bundle.write(f, name)
    print(f"Source: {commit}\nArchive SHA256: {digest(archive)}\nFiles: {len(files)}")


def stage(archive, expected, commit, releases):
    check_commit(commit)
    if not re.fullmatch(r"[0-9a-f]{64}", expected) or digest(archive) != expected:
        raise ValueError("Archive SHA256 differs from the independent build receipt")
    releases = releases.resolve(strict=True)
    release = releases / f"{commit}-{expected[:12]}"
    if release.exists():
        raise ValueError(f"Release already exists; not replacing it: {release.name}")
    with zipfile.ZipFile(archive) as bundle:
        entries = bundle.infolist()
        if len(entries) > MAX_FILES + 1 or sum(i.file_size for i in entries) > MAX_BYTES + 40:
            raise ValueError("Oversized archive")
        if len(entries) != len({i.filename for i in entries}):
            raise ValueError("Duplicate archive entry")
        if bundle.getinfo(META).file_size != 40 or bundle.read(META) != commit.encode("ascii"):
            raise ValueError("Archive belongs to a different source commit")
        assets = [i for i in entries if i.filename != META]
        check_bundle({i.filename for i in assets}, sum(i.file_size for i in assets))
        for i in assets:
            check_name(i.filename)
            kind = stat.S_IFMT(i.external_attr >> 16)
            if i.is_dir() or kind not in (0, stat.S_IFREG) or i.flag_bits & 1:
                raise ValueError("Only plain, unencrypted build files are supported")
        stage_dir = Path(tempfile.mkdtemp(prefix=".stage-", dir=releases))
        try:
            web = stage_dir / "web"
            web.mkdir()
            for i in assets:
                path = web / i.filename
                path.parent.mkdir(parents=True, exist_ok=True)
                with bundle.open(i) as in_file, path.open("xb") as out_file:
                    shutil.copyfileobj(in_file, out_file, 1024 * 1024)
                path.chmod(0o644)
            for directory, _, _ in os.walk(web):
                os.chmod(directory, 0o755)
            stage_dir.chmod(0o755)
            stage_dir.rename(release)
        finally:
            if stage_dir.exists():
                shutil.rmtree(stage_dir)
    print(release.name)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    commands = p.add_subparsers(dest="action", required=True)
    cmd = commands.add_parser("pack")
    cmd.add_argument("source", type=Path)
    cmd.add_argument("commit")
    cmd.add_argument("archive", type=Path)
    cmd = commands.add_parser("stage")
    cmd.add_argument("archive", type=Path)
    cmd.add_argument("sha256")
    cmd.add_argument("commit")
    cmd.add_argument("releases", type=Path)
    args = p.parse_args()
    try:
        if args.action == "pack":
            pack(args.source, args.commit, args.archive)
        else:
            stage(args.archive, args.sha256, args.commit, args.releases)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        p.exit(1, f"Release not installed: {error}\n")
