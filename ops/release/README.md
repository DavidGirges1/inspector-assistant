# Release Automation & Channel Management

All three release channels are strictly separated:

1. **Web (`inspector-preview.service`)** — Sealed static Flutter web build served on Contabo loopback `127.0.0.1:18567` from `/srv/inspector-assistant/current/web`.
2. **Private Android (`private` flavor)** — Standalone production-signed APK with ECDSA P-256 signed `manifest.json` + `manifest.json.sig` served over HTTPS (GitHub Releases public channel or private loopback `127.0.0.1:18568`).
3. **Google Play (`play` flavor)** — Signed AAB with Google Play In-App Updates (flexible flow) and **zero** `REQUEST_INSTALL_PACKAGES` permission.

## Publishing the next release

1. Bump `version:` in `apps/inspector/pubspec.yaml` monotonically (for example `1.0.1+3` → `1.0.2+4`).
2. Commit and push to your release branch.
3. Run the unified release tool:

```sh
# Web (build, seal, pack, receipt; add --deploy-host to stage and promote)
python3 ops/release/publish_release.py web --output dist/inspector-web.zip

# Private Android APK + signed manifest
python3 ops/release/publish_release.py android-private \
  --output-dir dist/android-private \
  --manifest-url https://127.0.0.1:18568/manifest.json \
  --apk-base-url https://127.0.0.1:18568 \
  --allowed-host 127.0.0.1 \
  --pubkey-spki-file /path/to/manifest-signing.pub.spki.b64 \
  --privkey-pem-file /path/to/manifest-signing.pem \
  --signing-cert-sha256 <CERT_SHA256>

# Google Play AAB
python3 ops/release/publish_release.py android-play --output-dir dist/android-play
```

For the private Android channel, always upload the immutable `.apk` first, verify its SHA-256 on the host, then atomically replace `manifest.json` and `manifest.json.sig` (`mv -f`).

## Publishing a GitHub Release (public distribution)

```sh
# 1. Build signed private APK configured for GitHub Releases auto-updates
python3 ops/release/publish_release.py android-private \
  --output-dir dist/android-private \
  --manifest-url https://github.com/DavidGirges1/inspector-assistant/releases/latest/download/manifest.json \
  --apk-base-url https://github.com/DavidGirges1/inspector-assistant/releases/download/v<VERSION> \
  --allowed-host github.com,objects.githubusercontent.com,release-assets.githubusercontent.com,raw.githubusercontent.com \
  --pubkey-spki-file /path/to/manifest-signing.pub.spki.b64 \
  --privkey-pem-file /path/to/manifest-signing.pem \
  --signing-cert-sha256 <CERT_SHA256>

# 2. Tag and publish the release with:
#    - inspector-assistant-private-<VERSION>+<CODE>.apk
#    - manifest.json
#    - manifest.json.sig
#    - inspector-assistant-web-<VERSION>+<CODE>.zip
#    - SHA256SUMS.txt
```

## Rollback & withdrawal

- **Web**: switch `/srv/inspector-assistant/current` atomically back to the previous release directory:
  ```sh
  python3 ops/release/publish_release.py rollback-web --deploy-host root@<VPS_HOST> --release <PREV_COMMIT>-<PREV_SHA12>
  ```
- **Private Android**: do **not** attempt Android downgrades. To withdraw a bad release, replace `manifest.json` + `manifest.json.sig` with the last known good metadata (so new clients stop seeing it) and issue a higher `versionCode` forward-fix APK.
- **Google Play**: halt rollout in Play Console and promote a higher `versionCode` corrective AAB.

## One-time migration from debug-signed builds

Android forbids replacing a debug-signed APK with a production-signed APK in place. Before transitioning any device running an older debug-signed build:
1. Open the draft menu (`⋮`) → **Back up inspection** → **Save backup** (`.iab`) for every inspection.
2. Verify the `.iab` file exists outside app storage.
3. Uninstall the old debug build, install the production-signed APK, then tap **Restore backup**.
4. Future production-signed updates install in place with zero data loss.
