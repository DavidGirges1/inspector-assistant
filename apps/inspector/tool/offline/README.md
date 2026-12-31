# Offline startup for the static web pilot

From the repository root, build the Flutter app with its pinned dependencies and local rendering resources, then seal the **staged build**, not a live server directory:

```sh
cd apps/inspector
flutter pub get --enforce-lockfile
dart tool/prepare_web.dart
flutter build web --no-web-resources-cdn --no-wasm-dry-run
python3 tool/seal_web.py build/web
```

The sealer locates the pinned SDK through `FLUTTER_ROOT` or the `flutter` executable on `PATH`. It bundles the SDK’s licensed Roboto regular and bold fonts so English UI text does not require a Google Fonts request. Other scripts or missing glyphs may still require the platform’s usual fallback fonts. This is not a claim of offline coverage for every script.

For the iPhone pilot, open the approved HTTPS address in Safari, use **Share → Add to Home Screen** (enable **Open as Web App** if offered), then open the new icon **while online**. Do not enter real work in a Safari tab first: a Home Screen install can have different local storage. Wait for **Offline ready** in the app, then practice the offline and backup checks below. The manifest keeps its app ID, launch URL and scope stable relative to the deployed base. Its same-origin install request includes credentials for the private HTTPS pilot gate; do not embed credentials in the address or icons.

Serve that exact directory on one dedicated HTTPS origin (loopback is fine for local testing). Keep the origin stable between releases: local drafts belong to this browser profile and origin. Serve the worker and bootstrap without long-lived HTTP caching, with the correct JavaScript and WebAssembly types. Activate releases atomically and keep a rollback copy. Unsealed development builds do not register the Inspector worker.

A first online visit must finish installing and verifying the static assets before the app opens its local inspection database. The startup bootstrap checks its exact seal token against the controlling worker; an incomplete or mixed release cannot open a new inspection. Retry after reconnecting if verification fails. The worker caches only the generated allowlist of app code, icons, bundled fonts, rendering files and local database engine. It does not cache PDF uploads, photos, API responses, query-string URLs or cross-origin requests. Notes and private files remain in the app's local database, not in the asset cache. On startup the worker inventories the sealed static asset URLs. If a member is missing, it repairs only the missing files against that release’s digests while online. A failed repair cannot start an unverified runtime or erase private work. If offline, reconnect and tap **Try again**; do not clear site data to fix an update. This can repair app files, **not** inspection data. Clearing browser data, storage eviction, an unavailable renderer resource, or using a different browser/profile may still prevent recovery; this is not a backup. Do not report cold-offline readiness on a device until tested on that device. Use synthetic files during the pilot.

After publishing a new release, automatic checks run on opening, returning to the app, reconnection, and periodically while visible and online. iOS may suspend closed or backgrounded web apps: do not promise a background download while closed or an update while offline. A verified update stages in the background. Finish and save work, close every Inspector browser tab or installed web-app window, and reopen: the browser activates the waiting version only when the old clients are gone. Older Inspector builds may display the previous Restart action; it is deliberately refused by the new worker. No tab heartbeat, timeout or apparently idle editor can override the browser lifecycle. An interrupted or checksum-mismatched update leaves the working release in place. A damaged waiting download repairs in the background without holding the active workspace open; if it naturally activates incomplete while offline, its predecessor’s static cache is retained and the app asks to reconnect instead of starting unverified code. Only Inspector’s own obsolete release caches are removed, never inspection records or backup files.

For an independent synthetic browser regression, use an environment with Python Playwright and installed Chromium/WebKit engines (set `CHROMIUM_PATH` or `WEBKIT_PATH` if needed):

```sh
python3 tool/offline/test_browser.py
INSPECTOR_TEST_BROWSER=webkit python3 tool/offline/test_browser.py
python3 tool/offline/test_authenticated_manifest.py
```

The WebKit fixture uses a 390×844 mobile viewport, not an iPhone device. Both engines run synthetic tests for partially evicted caches, rejected repairs, reconnection and stable manifest identity. This fixture stops its local server and relaunches a persistent browser; it also checks allowlist boundaries, boot-token consistency, good/bad updates, and refusal of legacy activation commands. Run `test_web_update_e2e.py OLD_WEB NEW_WEB OLD_VERSION NEW_VERSION --backup NORTH_BAY_FIXTURE.iab` with actual sealed builds for the old-to-new Flutter workflow, including a backup of synthetic records before and after a server-off restart. It does not replace the real Flutter capture, save, cold-reopen and photo tests on the actual deployed candidate.
