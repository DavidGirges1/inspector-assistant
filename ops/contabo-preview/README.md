# Contabo: private static preview

**Synthetic inspections only.** The current Flutter web product keeps drawings, notes and photos in the visitor's own browser. This does not provide accounts, cloud backups, sync or tenant isolation. Clearing site data loses local drafts. Use the same browser profile and origin when testing. Do not use this service for real inspections or change DNS to point at it.

Deploy only the compiled web files. Do not transfer the repository, customer files, signing material, debug maps or package caches. This service runs a separate unprivileged nginx instance; it neither uses nor reloads the shared public nginx process. There is no database, upload endpoint, API proxy or public listener. No Docker or Flutter SDK is required on the VPS.

## Build receipt

Use a clean integrated checkout with the offline sealer and a reviewed, signed-off candidate. Run the root README's pinned Flutter/Dart tests, web setup and release build (local web resources) on the build host. If the sealer is missing, stop rather than call the release offline-ready. Record the full tested commit and the archive hash from this command in the release handoff. Confirm the built files contain only approved static application assets and synthetic examples.

```sh
COMMIT=$(git rev-parse HEAD)
python3 apps/inspector/tool/seal_web.py apps/inspector/build/web
python3 ops/contabo-preview/release.py pack apps/inspector/build/web "$COMMIT" /private/handoff/inspector-web.zip
```

The packer omits compiler maps, dependency listings and the Flutter build ID. Transfer the package over an authenticated private channel to an operator-owned directory. Obtain the expected SHA-256 and source commit from the independent build receipt, not from the transferred archive. Never paste credentials or unpack unverified files into a public webroot.

## Stage and switch on the VPS

Requires Ubuntu nginx and Python 3.12+, a free port 18567, and release management by a trusted operator. Service configuration and the script must come from reviewed project code, not from the release ZIP. Refuse an unexpected pre-existing path or service; do not override another application.

```sh
# As a trusted operator. Set ARCHIVE, SHA256 and COMMIT from the handoff.
set -eu
base=/srv/inspector-assistant
install -d -m 0755 "$base/releases" /etc/inspector-assistant
release=$(python3 ops/contabo-preview/release.py stage "$ARCHIVE" "$SHA256" "$COMMIT" "$base/releases")
# Record the output, if present, before switching for rollback:
readlink "$base/current" || true
ln -s "releases/$release" "$base/.next-$$"
mv -Tf "$base/.next-$$" "$base/current"
install -m 0644 ops/contabo-preview/nginx.conf /etc/inspector-assistant/nginx.conf
install -m 0644 ops/contabo-preview/inspector-preview.service /etc/systemd/system/inspector-preview.service
systemctl daemon-reload
systemctl enable --now inspector-preview.service
```

Keep the release directories and unit/config root-owned and not writable by the preview user. Unchanged nginx configuration needs no service restart when changing releases. If updating its dedicated configuration, restart **only** `inspector-preview.service`. Never call `systemctl restart nginx` for this preview.

## Test the package without installing it

From `ops/contabo-preview`, run `python3 -B -m unittest -v test_release.py` and `python3 -B test_serve.py /usr/sbin/nginx /etc/nginx/mime.types`. The latter uses synthetic files, temporary paths and a random loopback port, exercises switch/rollback and stops its own test process. These checks do not verify the Flutter app or a VPS deployment.

## Verify and roll back

- Verify `systemctl is-active inspector-preview` and `ss -ltn`. This process must bind **127.0.0.1:18567 only**. No other services should change.
- Use GET on `http://127.0.0.1:18567/`, `/flutter_bootstrap.js`, `/drift_worker.js`, `/inspector-shell.js` and `/sqlite3.wasm`. Expect 200, `application/wasm` for WASM, the COOP/COEP headers, and 404 on a missing asset and `/api/health`. No fallback HTML for missing assets.
- Use an authorized SSH local forward to this loopback listener and open localhost in the test browser. Import a synthetic plan, create one observation with a photo, reload the **same origin**, then check the original page, coordinates and photo. Do not claim cold-offline startup or native camera support based on an HTTP health check.
- To roll back, atomically replace `current` with a link to the previously recorded release using the same two link/move commands. Keep releases until the new build passes. If first boot fails, stop and disable **only** `inspector-preview.service`.
- Do not expose this preview on the VPS IP or a shared app hostname. Public release needs a dedicated authorized hostname/HTTPS, reviewed access/storage boundaries and real browser tests. Team mode with customer files also requires verified membership authorization, private file storage, backup/restore, retention and tested sync. An offline local draft is not a server backup.

**iPhone pilot is a separate opt-in service:** see [one stable authenticated HTTPS origin](../../docs/iphone-pilot-release.md). Never expose this private preview listener to serve phones.
