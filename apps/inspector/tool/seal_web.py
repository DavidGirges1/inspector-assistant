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
BOOT_TOKEN = re.compile(r"(/\* inspector-boot-token \*/ \x27)(?:__INSPECTOR_BOOT_TOKEN__|[a-f0-9]{64})(\x27)")
ROOT_ASSETS = {
    "index.html", "manifest.json", "favicon.png", "version.json",
    "flutter_bootstrap.js", "flutter.js", "main.dart.js", "local-files.js",
    "sqlite3.wasm", "drift_worker.js",
}
# Pin the SDK fallback font and app-owned report/sample files, never user drawings or photos.
BUNDLED = {
    "assets/fonts/fallback/Roboto-Regular.ttf": "79e851404657dac2106b3d22ad256d47824a9a5765458edb72c9102a45816d95",
    "assets/assets/training-sheet.pdf": "dbc2215a1e1e5a7c0f8a3378ba7bc8837c518f476dfc4cb56a2dc2ce0fddc063",
    "assets/assets/report/DejaVuSans.ttf": "57f73e11f51999432bf7ab22ce55b6f945d5eca1bf824404cfa9ec2e3718c84e",
    "assets/assets/report/FONT-LICENSE.txt": "63d3ba759d12804c5b31a9d5940d855c1820d1f5999e6b0872eb1c7ff045fbc9",
}
REQUIRED = {
    "index.html", "flutter_bootstrap.js", "main.dart.js", "sqlite3.wasm", "drift_worker.js",
    "local-files.js", "manifest.json", "icons/Icon-192.png",  # Home Screen touch icon
}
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
    families = json.loads(manifest.read_text(encoding="utf-8"))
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
    manifest.write_text(json.dumps(families, ensure_ascii=False), encoding="utf-8")


def seal(root):
    root = root.resolve(strict=True)
    if any(not (root / name).is_file() for name in REQUIRED):
        raise ValueError("incomplete Flutter web build; run prepare_web.dart and flutter build web first")
    if any(path.is_symlink() for path in root.rglob("*")):
        raise ValueError("symlinks are not permitted in a release")
    bootstrap = root / "flutter_bootstrap.js"
    if bootstrap.is_symlink():
        raise ValueError("invalid symlinked bootstrap")
    js = bootstrap.read_text(encoding="utf-8")
    if js.count(BOOT_OFF) + js.count(BOOT_ON) != 1:
        raise ValueError("build does not contain the Inspector Assistant bootstrap; rebuild the exact source")
    # Canonicalize any existing token to permit deterministic re-sealing. A
    # second (full shell) hash still checks the actual, patched bootstrap.
    normalized, n = BOOT_TOKEN.subn(r"\g<1>__INSPECTOR_BOOT_TOKEN__\g<2>", js.replace(BOOT_OFF, BOOT_ON))
    if n != 1:
        raise ValueError("build does not contain exactly one Inspector boot token; rebuild the exact source")
    sealed_bootstrap = normalized.encode("utf-8")
    bundle_text_font(root)
    files = {}
    total = 0
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        if not path.is_file() or not (rel in ROOT_ASSETS or rel in BUNDLED or ASSET.fullmatch(rel)):
            continue
        data = sealed_bootstrap if path == bootstrap else path.read_bytes()
        if rel in BUNDLED and hashlib.sha256(data).hexdigest() != BUNDLED[rel]:
            raise ValueError("unexpected bundled sample/report asset: " + rel)
        if not data:
            raise ValueError("empty static asset: " + rel)
        files[rel] = "sha256-" + base64.b64encode(hashlib.sha256(data).digest()).decode("ascii")
        total += len(data)
    install_manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
    icons = {icon["src"] for icon in install_manifest["icons"]}
    if not icons or not icons <= files.keys():
        raise ValueError("Home Screen manifest references missing or unsealed icons")
    # A cached manifest alone is not enough: every referenced font must be in the shell.
    font_manifest = json.loads((root / "assets/FontManifest.json").read_text(encoding="utf-8"))
    fonts = {"assets/" + font["asset"] for family in font_manifest for font in family["fonts"]}
    missing_fonts = fonts.difference(files)
    if missing_fonts:
        raise ValueError("font manifest references unsealed assets: " + ", ".join(sorted(missing_fonts)))
    app_version = "dev"
    version_file = root / "version.json"
    if version_file.is_file():
        try:
            meta = json.loads(version_file.read_text(encoding="utf-8"))
            v = meta.get("version", "")
            b = meta.get("build_number", "")
            if v:
                app_version = f"{v}+{b}" if b else str(v)
        except Exception:
            pass
    template = (HERE / "offline" / "worker.js").read_text(encoding="utf-8")
    boot_token = hashlib.sha256((json.dumps(files, sort_keys=True, separators=(",", ":")) + template).encode("utf-8")).hexdigest()
    patched_bootstrap = BOOT_TOKEN.sub(r"\g<1>" + boot_token + r"\g<2>", normalized).encode("utf-8")
    files["flutter_bootstrap.js"] = "sha256-" + base64.b64encode(hashlib.sha256(patched_bootstrap).digest()).decode("ascii")
    total += len(patched_bootstrap) - len(sealed_bootstrap)
    encoded = json.dumps(files, sort_keys=True, separators=(",", ":"))
    version = hashlib.sha256((encoded + template).encode("utf-8")).hexdigest()
    output = (
        template.replace("__INSPECTOR_ASSETS__", encoded)
        .replace("__INSPECTOR_VERSION__", version)
        .replace("__INSPECTOR_APP_VERSION__", app_version)
        .replace("__INSPECTOR_BOOT_TOKEN__", boot_token)
    )
    # Only touch the disposable staging directory after the inventory fully validates.
    bootstrap.write_bytes(patched_bootstrap)
    (root / "inspector-shell.js").write_text(output, encoding="utf-8")
    return len(files), total, version


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build_dir", type=Path, help="standalone flutter build web output")
    args = parser.parse_args()
    count, size, digest = seal(args.build_dir)
    print(f"Sealed {count} static assets ({size:,} bytes); shell {digest[:12]}")
