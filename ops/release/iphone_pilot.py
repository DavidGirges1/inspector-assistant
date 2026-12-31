#!/usr/bin/env python3
"""Opt-in, web-only pilot release. Installed controller is read-only to both service users."""
import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

sys.dont_write_bytecode = True
import public_web

REMOTE = "https://github.com/DavidGirges1/inspector-assistant.git"
REF = "refs/heads/main"
SHA = re.compile(r"[a-f0-9]{40}")
RELEASE = re.compile(r"[a-f0-9]{40}-[a-f0-9]{12}")


def need(ok, reason):
    if not ok:
        raise ValueError(reason)


def git(*args, cwd=None):
    return subprocess.check_output(["git", "-c", "core.hooksPath=/dev/null", *args], cwd=cwd, text=True).strip()


def approved():
    found = git("ls-remote", "--exit-code", "--refs", REMOTE, REF).split()
    need(len(found) == 2 and SHA.fullmatch(found[0]) and found[1] == REF, "Cannot identify reviewed main")
    return found[0]


@contextlib.contextmanager
def lock(directory):
    with (directory / ".lock").open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


@contextlib.contextmanager
def shared_slot(path):
    """Honor an existing host-wide flock; never create or replace a host lock."""
    if not path:  # manual, operator-conflict-checked builds only
        yield True
        return
    need(os.path.isabs(path), "Shared build lock must be an absolute operator-owned path")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        need(stat.S_ISREG(info.st_mode), "Expected existing shared lock file")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
            return
        yield True
    finally:
        os.close(fd)


def ready(inbox):
    """Build only a changed protected main; run only under the isolated builder."""
    with lock(inbox):
        commit = approved()
        package = inbox / commit
        failed = inbox / ("failed-" + commit)
        if package.is_dir() or failed.exists():
            print("Already staged or held:", commit)
            return
        with tempfile.TemporaryDirectory(dir=inbox, prefix=".build-") as td:
            work = Path(td)
            source = work / "source"
            source.mkdir()
            git("init", "-q", cwd=source)
            git("fetch", "-q", "--depth=1", REMOTE, REF, cwd=source)
            git("checkout", "-q", "--detach", "FETCH_HEAD", cwd=source)
            if git("rev-parse", "HEAD", cwd=source) != commit:
                print("Newer push; next poll will build it.")
                return
            out = work / "out"
            out.mkdir()
            try:
                subprocess.run([sys.executable, "-B", "ops/release/publish_release.py",
                                "web", "--output", str(out / "web.zip")], cwd=source, check=True)
            except subprocess.CalledProcessError:
                failed.touch()
                raise
            if approved() != commit:
                print("Newer push; discarding obsolete candidate.")
                return
            out.chmod(0o750)
            for filename in ("web.zip", "web.receipt.json"):
                (out / filename).chmod(0o640)
            out.rename(package)
            print("Built and tested:", commit)


@contextlib.contextmanager
def regular(dirfd, name, limit):
    # The lower-privilege builder owns the inbox. Read only bounded regular files
    # from one directory descriptor; never follow its aliases into the host.
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dirfd)
    with os.fdopen(fd, "rb") as f:
        info = os.fstat(fd)
        need(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= limit, "Invalid build artifact")
        yield f


def stage(inbox, base, commit):
    """Copy candidate to private scratch, re-hash, publish only verified worker resources."""
    need(SHA.fullmatch(commit), "Invalid expected commit")
    releases = base / "releases"
    with tempfile.TemporaryDirectory(dir=releases, prefix=".verify-") as td:
        work = Path(td)
        archive = work / "web.zip"
        fd = os.open(inbox / commit, os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            with regular(fd, "web.receipt.json", 4096) as f:
                receipt = json.loads(f.read(4097))
            need(receipt.get("channel") == "web" and receipt.get("commit") == commit and
                 re.fullmatch(r"[a-f0-9]{64}", receipt.get("sha256", "")), "Wrong build receipt")
            size = receipt.get("bytes")
            need(type(size) is int and 0 < size <= public_web.MAX_BYTES + 2 * 1024 * 1024,
                 "Archive exceeds limit")
            with regular(fd, "web.zip", size) as f, archive.open("xb") as dest:
                left = size
                while left and (chunk := f.read(min(left, 1024 * 1024))):
                    dest.write(chunk)
                    left -= len(chunk)
                need(left == 0 and not f.read(1), "Archive size changed")
        finally:
            os.close(fd)
        digest = public_web.sha(archive)
        need(digest == receipt["sha256"], "Archive differs from build receipt")
        immutable = releases / (commit + "-" + digest[:12])
        if immutable.exists():
            need((immutable / "archive.sha256").read_text().strip() == digest, "Release identity conflict")
            return immutable.name
        web = public_web.stage_flat(archive, commit, work)
        allowed = public_web.sealed_assets(web, receipt["versionName"], receipt["versionCode"], commit)
        need({"manifest.json", "version.json", "index.html", "flutter_bootstrap.js", "inspector-shell.js",
              "drift_worker.js", "sqlite3.wasm", "local-files.js", "SOURCE_COMMIT"} <= allowed, "Incomplete iPhone web shell")
        output = work / "verified"
        for rel in sorted(allowed):
            target = output / "web" / rel
            target.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
            shutil.copyfile(web / rel, target)
        (output / "archive.sha256").write_text(digest + "\n", encoding="ascii")
        # Installer umasks must not prevent the separate nginx user reading the public shell.
        for path in [output, *output.rglob("*")]:
            path.chmod(0o755 if path.is_dir() else 0o644)
        output.rename(immutable)
        return immutable.name


def active(base):
    current = base / "current"
    if not current.is_symlink():
        need(not current.exists(), "Existing current path is not ours")
        return None
    target = Path(os.readlink(current))
    need(len(target.parts) == 2 and target.parts[0] == "releases" and RELEASE.fullmatch(target.name),
         "Unexpected current target")
    return target.name


def switch(base, name):
    active(base)
    need(RELEASE.fullmatch(name) and (base / "releases" / name / "web/index.html").is_file(),
         "Unknown verified release")
    with tempfile.TemporaryDirectory(dir=base, prefix=".switch-") as t:
        link = Path(t) / "next"
        link.symlink_to("releases/" + name)
        os.replace(link, base / "current")


def smoke(origin, netrc, web):
    parts = urlsplit(origin)
    need(parts.scheme == "https" and parts.hostname and not parts.username and not parts.password and
         parts.path in ("", "/") and not parts.query and not parts.fragment, "Use a stable HTTPS origin")
    # Explicit config avoids curlrc redirects/proxy overrides. A restricted dedicated vhost is required.
    args = ["curl", "-q", "--silent", "--show-error", "--proto", "=https", "--max-time", "30", "--max-filesize", "10485760"]
    def get(path, *extra):
        return subprocess.check_output(args + list(extra) + [origin.rstrip("/") + "/" + path])
    # A CDN/vhost may protect documents but exempt JS, WASM or the manifest.
    # Sample GETs without any credentials, before checking bytes as the probe user.
    for protected in ("", "main.dart.js", "inspector-shell.js", "manifest.json", "local-files.js",
                      "sqlite3.wasm", "SOURCE_COMMIT"):
        need(get(protected, "-o", "/dev/null", "-w", "%{http_code}") in (b"401", b"403"),
             "Ungated pilot resource: /" + protected)
    conn = ["--netrc-file", str(netrc), "--basic"]
    for name in ("index.html", "SOURCE_COMMIT", "manifest.json", "flutter_bootstrap.js",
                 "inspector-shell.js", "drift_worker.js", "local-files.js", "sqlite3.wasm"):
        path = "" if name == "index.html" else name
        need(get(path, *conn, "--fail") == (web / name).read_bytes(), "Wrong live asset: " + name)
    headers = get("sqlite3.wasm", *conn, "--head", "--fail").decode("latin-1").lower().splitlines()
    for expected in ("content-type: application/wasm", "cross-origin-opener-policy: same-origin",
                     "cross-origin-embedder-policy: require-corp", "x-content-type-options: nosniff"):
        need(expected in headers, "Missing HTTPS header: " + expected)
    need(any(line.startswith("cache-control:") and "no-store" in line for line in headers), "Unexpected cache policy")
    for missing in ("api/health", "__not_an_asset.js"):
        need(get(missing, *conn, "-o", "/dev/null", "-w", "%{http_code}") == b"404", "Unexpected route or SPA fallback")


def promote(inbox, base, origin, netrc):
    with lock(base):
        if (base / "HOLD").exists():
            print("Held by operator; no activation")
            return
        head = approved()
        old = active(base)
        if (old and old[:40] == head) or not (inbox / head).is_dir():
            print("No new candidate ready")
            return
        candidate = stage(inbox, base, head)
        if approved() != head:
            print("Newer push; no activation")
            return
        switch(base, candidate)
        try:
            smoke(origin, netrc, base / "releases" / candidate / "web")
        except (OSError, ValueError, subprocess.CalledProcessError):
            (base / "HOLD").touch()
            if old:
                switch(base, old)
            else:
                (base / "current").unlink()
            raise
        print("Verified over HTTPS:", candidate, "previous:", old or "none")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    commands = p.add_subparsers(dest="action", required=True)
    for action in ("build", "publish", "rollback"):
        cmd = commands.add_parser(action)
        if action != "rollback":
            cmd.add_argument("--inbox", type=Path, required=True)
        if action != "build":
            cmd.add_argument("--base", type=Path, required=True)
        if action == "publish":
            cmd.add_argument("--origin", required=True)
            cmd.add_argument("--netrc-file", type=Path, required=True)
        if action == "rollback":
            cmd.add_argument("release")
    a = p.parse_args()
    need(os.geteuid() != 0, "Never run the builder or publisher as root")
    if a.action == "build":
        with shared_slot(os.environ.get("INSPECTOR_SHARED_BUILD_LOCK")) as available:
            if available:
                ready(a.inbox.resolve(strict=True))
            else:
                print("Shared VPS build slot busy; deferred without starting Flutter")
    elif a.action == "publish":
        promote(a.inbox.resolve(strict=True), a.base.resolve(strict=True), a.origin, a.netrc_file)
    else:
        with lock(a.base):
            (a.base / "HOLD").touch()
            switch(a.base, a.release)
            print("Rolled back; automatic publication is held. Verify the stable HTTPS origin.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        sys.exit(f"iPhone pilot release stopped: {exc}")
