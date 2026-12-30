# Public pilot update handoff

The public pilot is the [GitHub Releases channel](https://github.com/DavidGirges1/inspector-assistant/releases), not the private Contabo preview listener. The optional backend is not used by the offline client. Do not host customer drawings or photographs with the public static release.

## Existing installations

Verified published baseline: tag `v1.0.2`, build `1.0.2+4`, source `c5ef6505ffe8f745fc8e471e9777e1ad28df6899`. The existing private Android package is `com.inspectorassistant.inspector_assistant` with min SDK 24. Preserve both enrolled identities (they are public trust anchors):

- APK signing certificate SHA-256: `794e8330558e85b92a21b97dfbe17de577d797106abd3f227a2ed806a719caaf`
- Manifest ECDSA P-256 public SPKI DER SHA-256: `e8bb686cef6382e4f57deaf8e6c967c4a19a225dcd856f8efeda5621f668d671`

The v1.0.2 APK and its signature metadata must remain unchanged. Never create replacement identities just to unblock a release. The next reviewed stable candidate is `1.0.3+5`; changing source after acceptance requires its own review and rebuild.

## What automatic updates mean

| Distribution | Detection and activation | Keep the data |
|---|---|---|
| Android private channel, installed production-signed APK | HTTPS signed manifest at GitHub Latest; verify newer build, allowed origin, size, checksum, certificate and Android package. Download and stage without interrupting inspection. Android's installer applies the update with permission and consent. | Back up before a pilot transition. Update the existing app in place. Never request uninstall just to install a newer production build. |
| Installed web app at an authorized stable HTTPS or loopback origin | Browser stages a complete, integrity-checked shell from the **same origin**. New release becomes active after every old client closes. A download failure leaves the previous working shell. | Preserve origin, profile and local browser databases. Finish active edits and close every Inspector tab/window; then reopen. |
| Downloaded public web ZIP | Download the newer archive manually; extract separately. Stop the old launcher, start the new one on the same address (`http://127.0.0.1:7357/`). The normal service worker checks and stages the new shell. No remote archive auto-download is claimed. | Preserve profile, port and origin. A different browser profile or clearing site data would make records unavailable. |
| Google Play channel | Use Android's Play update flow only if the app has an actual Play installation and enrolled release. The Play AAB is not part of the verified current GitHub release. | Promote a compatible signed higher-build release via Play's supported rollout. |

During the first upgrade from the old web shell, its legacy UI may offer a Restart action. The new waiting worker refuses forced activation even if only one old tab remains. Saving the edit, closing **all** Inspector clients (including an installed web app window), giving the browser time to finish its lifecycle transition, and reopening is the correct safe action. If the running version still shows the verified update as waiting after an immediate reopen, save and close every window again; never force a worker activation or clear app data.

## Release gates

See [Release Automation & Channel Management](../ops/release/README.md) for signing, verification, staged GitHub draft release and promotion, and forward-fix/rollback instructions.

1. Start from the exact locally accepted source tree and check the remote branch and latest signed manifest have not changed. Verify the build number exceeds the latest real release.
2. The existing authorized signer must produce a production APK and matching signed P-256 manifest using the existing private signing identities, never a debug key or newly minted identity. Keep private keys and signing inputs outside source control, screenshots, public files, logs and chat. A staged CI artifact is not a public release.
3. Assemble the exact immutable APK, matching signed manifest and signature, compiled sealed web ZIP with stable public origin, and checksum inventory over only the four distributed files. Verify the package and source identifiers and all artifact bytes **before** moving Latest. Public manifests must not require embedded authorization secrets.
4. Run same-origin update tests from genuine previous released web bytes (not a fabricated older build). Verify complete download/approval/installation on a separately entrusted Android pilot device using its normal Android installer and an existing synthetic draft. Retain an independent backup. Do not rely on a successful unit test or unsigned APK as evidence of a working installed update.
5. Only after these gates, publish the complete release and independently verify the public Latest manifest, signature, final APK hash, tag/commit and web package. Roll back web via the previous immutable release when necessary, after preserving local drafts; Android needs a forward fix with a higher build number, not an in-place downgrade.

**Private Contabo preview:** its documented separate loopback listener is not an authorized public web host. Do not expose it via DNS, reuse another app's TLS route, or restart the shared web server. Follow the dedicated runbook only when authorized host access and rollback are available.

**Field gate:** keyboard and browser rehearsals are not actual field sign-off. Preserve the existing synthetic-only public-pilot scope until the engineer trial covers actual cameras, permissions, installation, low storage, abrupt termination, daylight, report/print review, and device-level accessibility.
