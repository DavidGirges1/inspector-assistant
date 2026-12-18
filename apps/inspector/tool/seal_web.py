"""Seal an isolated static Flutter release, never a document or upload directory."""
import argparse
import base64
import hashlib
import json
import os
import shutil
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
    r"|canvaskit/(?:(?:chromium|webparagraph)/)?canvaskit\.(?:js|wasm)"
    r"|assets/(?:AssetManifest\.bin(?:\.json)?|FontManifest\.json|NativeAssetsManifest\.json|NOTICES(?:\.Z)?)"
    r"|assets/packages/material_ui/shaders/ink_sparkle\.frag|assets/fonts/Roboto_LICENSE\.txt"
    r"|assets/(?:fonts|shaders)/[\w.-]+\.(?:otf|ttf|frag|vert)"
    r"|assets/packages/[\w-]+/(?:fonts/|assets/fonts/)[\w.-]+\.(?:otf|ttf|woff2?)"
    r"|assets/packages/(?:pdfrx|pdfrx_engine)/assets/[\w./-]+\.(?:m?js|wasm|bcmap|pfb|otf|ttf|dat))"
)


def bundle_text_font(root):
    # CanvasKit otherwise fetches the default UI font from a third-party origin.
    manifest = root / "assets" / "FontManifest.json"
    families = json.loads(manifest.read_text())
    if any(family["family"] == "Roboto" for family in families):
        return
    executable = shutil.which("flutter")
    sdk = os.environ.get("FLUTTER_ROOT") or (Path(executable).resolve().parents[1] if executable else None)
    if not sdk:
        raise ValueError("set FLUTTER_ROOT to the pinned Flutter SDK to bundle the default text font")
    source = Path(sdk) / "bin/cache/artifacts/material_fonts"
    pinned = {
        "Roboto-Regular.ttf": "79e851404657dac2106b3d22ad256d47824a9a5765458edb72c9102a45816d95",
        "Roboto-Bold.ttf": "7d0b991ee3e0be7af01ad7ea8cd2beea6c00a25e679a0226b6737f079aafff86",
        "Roboto_LICENSE.txt": "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
    }
    fonts = root / "assets/fonts"
    for file, digest in pinned.items():
        if hashlib.sha256((source / file).read_bytes()).hexdigest() != digest:
            raise ValueError("unexpected SDK font or license: " + file)
    fonts.mkdir(exist_ok=True)
    for file in pinned:
        shutil.copyfile(source / file, fonts / file)
    families.append({"family": "Roboto", "fonts": [
        {"asset": "fonts/Roboto-Regular.ttf", "weight": 400},
        {"asset": "fonts/Roboto-Bold.ttf", "weight": 700},
    ]})
    manifest.write_text(json.dumps(families, ensure_ascii=False))


def seal(root):
    root = root.resolve(strict=True)
    if any(not (root / name).is_file() for name in REQUIRED):
        raise ValueError("incomplete Flutter web build; run prepare_web.dart and flutter build web first")
    if any(path.is_symlink() for path in root.rglob("*")):
        raise ValueError("symlinks are not permitted in a release")
    bootstrap = root / "flutter_bootstrap.js"
    if bootstrap.is_symlink():
        raise ValueError("invalid symlinked bootstrap")
    js = bootstrap.read_text()
    if js.count(BOOT_OFF) + js.count(BOOT_ON) != 1:
        raise ValueError("build does not contain the Inspector Assistant bootstrap; rebuild the exact source")
    sealed_bootstrap = js.replace(BOOT_OFF, BOOT_ON).encode()
    bundle_text_font(root)
    files = {}
    total = 0
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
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
