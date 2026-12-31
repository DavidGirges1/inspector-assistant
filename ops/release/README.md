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

## Publishing a GitHub Release (public pilot)

The existing public pilot is [v1.0.2+4](https://github.com/DavidGirges1/inspector-assistant/releases/tag/v1.0.2).
Do not rotate its Android signing identity or P-256 manifest signing key.
The public anchors in `pilot_checks.py` come from the published APK and
signed manifest (verified signature and APK digest, not secrets).
Use the same package ID, private flavor and versioned APK path. Advance
both the stable version name and `versionCode`. The build reads and verifies
the live public manifest/signature before and after staging; a changed
baseline blocks the release. GitHub Releases is the public distribution path;
the Contabo services remain private loopback and are not exposed by this workflow.

### 1. Prepare and independently validate

On a trusted Linux signing host, install the pinned Flutter/Android SDK,
Python 3.12+ with `cryptography`, and Android SDK build-tools (including
`apksigner` and `aapt`). Keep existing signing credentials outside the
repository. Supply the existing Gradle signing environment/ignored
`android/key.properties`, matching manifest P-256 private key file, and
the published public SPKI (base64 DER). Never send these private materials
to chat, logs, artifacts or Git. The public APK must not embed a channel
Bearer token or custom CA. Compiled Dart defines are **not secret storage**.

For example, from the clean tested successor commit (`1.0.3+5`, with
the expected previous public version `1.0.2+4`):

```sh
cd ops/release && python3 -B -m unittest -v test_pilot_checks.py test_public_web.py
cd ../..
python3 ops/release/publish_release.py github-pilot \
  --output-dir /private/handoff/inspector-v1.0.3 \
  --pubkey-spki-file /trusted/path/manifest-signing.pub.spki.b64 \
  --privkey-pem-file /trusted/path/manifest-signing.pem \
  --previous-name 1.0.2 --previous-code 4 \
  --release-notes 'Reviewed changes from this tested revision'
```

This runs the locked Flutter web checks, seals and packs the web build,
builds a private signed APK, checks actual APK signature, package ID,
version, minimum OS, private permission and compiled public channel,
signs the manifest and verifies it against the **installed** public key.
It stages exactly the following five files in a new directory only after
the bundle passes validation:

- `inspector-assistant-private-1.0.3+5.apk`
- `inspector-assistant-web-1.0.3+5.zip`
- `manifest.json`
- `manifest.json.sig`
- `SHA256SUMS.txt` covering the four files above, not absent Play assets.

The signed manifest includes the exact source commit, byte count, APK hash
and signer identity. The public web archive's `SOURCE_COMMIT` must match. Its root contains
`launch.py`, `START.txt`, `SOURCE_COMMIT` and the sealed `web/` directory, including its matching `SOURCE_COMMIT`.
The public launcher is generated from the tested sealed-asset allowlist server
used by the private engineering preview; it does not serve unrelated files.
The public ZIP contains only the worker allowlist, and every sealed resource
hash is rechecked before staging or verifying a downloaded release.
The launcher retains the published `http://127.0.0.1:7357/` origin; it fails
instead of switching ports, and uses its own extracted directory regardless of
current working directory. A downloaded ZIP does not automatically fetch a
remote release. After obtaining/verifying a new ZIP and starting its launcher
on the original origin, the browser service worker handles shell activation.
Keep the same browser profile, back up drafts and close old tabs as directed.
The private Contabo packer has a separate flat ZIP format; never deploy the
public launcher ZIP to that service.
This is local verification, not proof of device installation or publication.

Alternatively, dispatch **Release build (manual)** with channel
`github-pilot`, reviewed release notes and the expected previous version.
The workflow has read-only repository permission and uploads only build
artifacts; it never publishes. On a new GitHub runner, a secret containing
a signer host's filesystem path is not sufficient. The repository owner
must securely provision the **existing** signing identity as
`INSPECTOR_ANDROID_KEYSTORE_B64` and `INSPECTOR_UPDATE_P256_PEM_B64`, with
the existing `INSPECTOR_KEYSTORE_PASSWORD`, `INSPECTOR_KEY_ALIAS` and
`INSPECTOR_KEY_PASSWORD` secrets. Those values are not in the repository.
The runner creates private temporary files and removes them on exit.
Use only a trusted reviewed revision; approval for source code is not
permission to run arbitrary unreviewed code with release secrets.
Legacy path-based private/Play options still require a build host on which
their supplied paths exist. Do not assume hosted CI secrets are configured.

### 2. Field-test a signed candidate before it becomes latest

On a supported real Android device or emulator with the existing production-signed
pilot installed, create a synthetic local draft containing notes and photos,
back it up, and exercise the updater from `1.0.2+4` in an authorized
staging setup. Since installed public clients fetch GitHub latest, a private
release draft is not a publicly reachable update. Use a trusted, controlled
test channel/fixture or manually sideload the **same candidate APK** to verify
Android in-place identity continuity; do not silently change the public latest
just to test. Keep the actual Android permission/installer acceptance with the
operator. Verify version, original draft, pin positions and photo bytes after
an in-place install, then cold-reopen offline. Record exact device/OS,
application signatures and checks. Synthetic unit tests alone cannot prove
the system installer or device storage survives an update.

### 3. Stage a draft on GitHub, verify, then promote

Only an authorized operator with release permission should tag/publish. Confirm
the remote tag `v1.0.3` resolves to the exact reviewed commit; never move an
existing published tag or overwrite a released APK. Confirm the previous
stable release is still the verified baseline. If a previous rollout was
withdrawn from latest, also confirm the candidate name and versionCode exceed
**every** previously distributed build, including that withdrawn build. Never
reuse an Android versionCode or a released tag. Stage a GitHub **draft**
release on that tag and upload only the five validated assets (no receipts,
unrelated files, signing keys, Play AAB or external data). For an authenticated
operator:

```sh
# TAG, COMMIT and ASSETS refer only to the approved candidate.
gh release create "$TAG" --verify-tag --draft --notes-file reviewed-notes.txt \
  "$ASSETS/inspector-assistant-private-1.0.3+5.apk" \
  "$ASSETS/inspector-assistant-web-1.0.3+5.zip" \
  "$ASSETS/manifest.json" "$ASSETS/manifest.json.sig" "$ASSETS/SHA256SUMS.txt"
# Choose a new empty verification directory outside the repository.
gh release download "$TAG" --dir "$VERIFY_DIR"
python3 ops/release/publish_release.py verify-pilot \
  --output-dir "$VERIFY_DIR" --version-name 1.0.3 --version-code 5 \
  --commit "$COMMIT" --previous-name 1.0.2 --previous-code 4
gh release view "$TAG" --json isDraft,tagName,targetCommitish,assets
```

Confirm the verified draft has precisely the five original assets and the
unchanged source tag. If any check fails, leave it a draft and the previous
latest unchanged. Recheck the current signed baseline immediately before
promotion. Only after device/manual release acceptance, use
`gh release edit "$TAG" --draft=false --latest`. This makes the complete
draft release latest together, rather than overwriting a live manifest or
publishing an incomplete set of assets. Public clients will check the new
signed manifest and require the normal Android installation confirmation.

Immediately verify the unauthenticated HTTPS latest manifest and detached
signature, immutable APK URL and downloaded APK hash; record the actual latest
release URL and operator-performed in-app check/download/installation on an
older signed build. If an update cannot be installed, do not claim rollout
success from a healthy manifest alone. Installed apps may continue to work
offline even if the update endpoint is down.


## Rollback & withdrawal

- **Web**: switch `/srv/inspector-assistant/current` atomically back to the previous release directory:
  ```sh
  python3 ops/release/publish_release.py rollback-web --deploy-host root@<VPS_HOST> --release <PREV_COMMIT>-<PREV_SHA12>
  ```
- **Private Android**: do **not** attempt Android downgrades. Public GitHub
  pilot: withdraw the bad release from latest using an authorized operator,
  mark the previous known-good immutable release latest, and verify its
  detached signed manifest publicly. Do not overwrite published APK or metadata
  assets or move release tags. Android clients already on the newer version
  must receive a higher `versionCode` forward-fix APK; preserve local drafts.
  Private loopback channel: separately switch the signed metadata to the
  previous known-good complete pair after checking its APK still exists.
- **Google Play**: halt rollout in Play Console and promote a higher `versionCode` corrective AAB.

## One-time migration from debug-signed builds

Android forbids replacing a debug-signed APK with a production-signed APK in place. Before transitioning any device running an older debug-signed build:
1. Open the draft menu (`⋮`) → **Back up inspection** → **Save backup** (`.iab`) for every inspection.
2. Verify the `.iab` file exists outside app storage.
3. Uninstall the old debug build, install the production-signed APK, then tap **Restore backup**.
4. Future matching-certificate updates are intended to install in place; verify draft preservation on the actual target device. Keep independent backups.

For an invited iPhone Home Screen installation, use the separate [web-only Contabo pilot](../../docs/iphone-pilot-release.md). It polls reviewed main on the VPS when explicitly enabled; it neither dispatches GitHub-hosted builds nor publishes Android binaries.
