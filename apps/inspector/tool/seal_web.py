"""Seal an isolated static Flutter release, never a document or upload directory."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re

HERE = Path(__file__).resolve().parent
BOOT_OFF = "/* inspector-release-offline */ false"
BOOT_ON = "/* inspector-release-offline */ true"
ROOT_ASSETS = {
    "index.html", "manifest.json", "favicon.png", "version.json",
    "flutter_bootstrap.js", "flutter.js", "main.dart.js",
    "sqlite3.wasm", "drift_worker.js",
}
REQUIRED = {"index.html", "flutter_bootstrap.js", "main.dart.js", "sqlite3.wasm", "drift_worker.js"}
# Only known app code, Flutter rendering assets and bundled PDF renderer files.
ASSET = re.compile(
    r"(?:icons/Icon-(?:maskable-)?(?:192|512)\.png"
    r"|canvaskit/(?:chromium/)?[a-zA-Z0-9_.-]+\.(?:js|wasm)"
    r"|assets/(?:AssetManifest\.bin(?:\.json)?|FontManifest\.json|NativeAssetsManifest\.json|NOTICES(?:\.Z)?)"
    r"|assets/(?:fonts|shaders)/[\w.-]+\.(?:otf|ttf|frag|vert)"
    r"|assets/packages/[\w-]+/(?:fonts/|assets/fonts/)[\w.-]+\.(?:otf|ttf|woff2?)"
    r"|assets/packages/(?:pdfrx|pdfrx_engine)/assets/[\w./-]+\.(?:m?js|wasm|bcmap|pfb|otf|ttf|dat))"
)


def seal(root):
    root = root.resolve(strict=True)
    if any(not (root / name).is_file() for name in REQUIRED):
        raise ValueError("incomplete Flutter web build; run prepare_web.dart and flutter build web first")
    bootstrap = root / "flutter_bootstrap.js"
    if bootstrap.is_symlink():
        raise ValueError("invalid symlinked bootstrap")
    js = bootstrap.read_text()
    if js.count(BOOT_OFF) + js.count(BOOT_ON) != 1:
        raise ValueError("build does not contain the Inspector Assistant bootstrap; rebuild the exact source")
    sealed_bootstrap = js.replace(BOOT_OFF, BOOT_ON).encode()
    files = {}
    total = 0
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        if path.is_symlink():
            raise ValueError("symlinks are not permitted in a release")
        if not path.is_file() or not (rel in ROOT_ASSETS or ASSET.fullmatch(rel)):
            continue
        data = sealed_bootstrap if path == bootstrap else path.read_bytes()
        if not data:
            raise ValueError("empty static asset: " + rel)
        files[rel] = "sha256-" + base64.b64encode(hashlib.sha256(data).digest()).decode("ascii")
        total += len(data)
    encoded = json.dumps(files, sort_keys=True, separators=(",", ":"))
    template = (HERE / "offline" / "worker.js").read_text()
    version = hashlib.sha256((encoded + template).encode()).hexdigest()
    output = template.replace("__INSPECTOR_ASSETS__", encoded).replace("__INSPECTOR_VERSION__", version)
    # Only touch the disposable staging directory after the inventory fully validates.
    if BOOT_OFF in js:
        bootstrap.write_bytes(sealed_bootstrap)
    (root / "inspector-shell.js").write_text(output)
    return len(files), total, version


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build_dir", type=Path, help="standalone flutter build web output")
    args = parser.parse_args()
    count, size, digest = seal(args.build_dir)
    print(f"Sealed {count} static assets ({size:,} bytes); shell {digest[:12]}")
