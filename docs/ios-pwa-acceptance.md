# iPhone pilot acceptance (Home Screen web app)

Use one dedicated, stable HTTPS origin for Inspector Assistant. The existing Flutter web implementation is the product, not a separate iOS codebase. No Apple Developer membership is required for this Home Screen pilot. The public Android APK and its signed updater are separate; do not change published tags, manifests or packages for this web qualification.

**Scope:** one authorized pilot user, synthetic documents and photos only until field acceptance. The web client keeps inspections locally; it is not team sync, server backup, or account-based access to customer files. A website cache is not a backup. A successful browser test is not an iPhone test.

## Before the iPhone test

1. Record the candidate commit, sealed web release version/hash, URL, iPhone model, iOS version, date and free storage. Use the reviewed Contabo staging/promotion runbook. Test the exact release bytes, not a Flutter development server or the ZIP's localhost desktop launcher.
2. Verify HTTPS, restrictive dedicated-host configuration, worker/bootstrap revalidation, proper MIME for Wasm, cross-origin isolation headers, no CDN script rewriting, and no public access to another service. Keep pilot access private; verify that access control does not redirect a worker asset to a sign-in page. Confirm each validated asset can be fetched, and unknown paths or APIs fail rather than serve misleading HTML.
3. Have the test user open the URL in Safari and choose Share → Add to Home Screen. If offered, enable Open as Web App. Close Safari and launch from the Inspector icon. Keep using the same installed icon and origin for this test; Safari and the Home Screen installation may have separate local data. Edit a given inspection in one window only: simultaneous edits (including photo changes) to one observation are not qualified.
4. Wait for the verified shell to report **Offline ready**, check Device status/local storage and confirm a database save/reopen. Note whether the browser grants persistent storage. A temporary/in-memory-only database is not acceptable. Browser persistence does not replace independent backups.

## Device acceptance matrix

Mark each result `PASS`, `FAIL`, or `NOT RUN`; preserve evidence with synthetic data only. Do not delete or clear actual work to test failures.

| Check | Action and acceptance |
|---|---|
| First launch | On the target iPhone, load the bundled UI, import a synthetic multi-page PDF from Files, zoom/pan and place a numbered pin. No reliance on external rendering/font URLs. |
| Offline cold launch | Enable Airplane Mode and manually turn off Wi-Fi. Close the web app through the app switcher, reopen from the installed icon, and open the same drawing. The local app, PDF, notes and existing photos remain usable without HTTP. |
| Offline edit and photos | While disconnected, add two notes and distinct synthetic photos with the camera and Files/Photos picker. Cancel once, deny camera once, retry, and check the notes and pin association survived. Repeat with a photo in the phone's usual format (including HEIC where offered), plus portrait/landscape JPEG, and a larger drawing. If a format is unsupported, give a clear way to attach a compatible photo and preserve the existing note; never silently drop or mislabel evidence. |
| Process death | After a saved observation, swipe the app away, reboot the iPhone while offline, then reopen. Verify saved pin count, page/coordinates, text and attachment count. Test an interrupted editor separately, distinguish unsaved text from durable notes, and never claim an uncommitted image was saved. |
| Reports | In Airplane Mode, generate PDF and editable DOCX, save each to Files, reopen both in their appropriate apps, and compare note text, image count and placement. Test Arabic/mixed-English notes if required. A preview or an anchor click is not proof the file exists. |
| Independent backup | Use Back up inspection, save .iab to Files outside the PWA, confirm nonzero bytes and restore as a new synthetic draft. Inspect the restored PDF, pin numbers, coordinates, notes and photos. A report is not a restorable backup. Original backup photos may contain metadata; backups are not encrypted, so store them privately. |
| Network failure | Start another test inspection with connection interrupted or server down. Previously saved local work stays accessible; failed operations explain how to retry without deleting data. |
| Storage pressure | On a disposable synthetic profile only, test unavailable/low storage and quota failures; no falsely successful saves or fabricated "Offline ready". Restore the original synthetic data from its independent .iab if needed. Do not deliberately fill or purge the user's real device. |
| Update while editing | With release A installed, publish verified release B on the same pilot origin. While editing a note, reconnect and let the app check for updates. The app must remain usable on A and never replace an active editor. |
| Interrupted update | While B is staging, interrupt the connection. A remains usable offline and no partially downloaded release activates. Reconnect and wait for verified B to be ready. |
| Safe restart | Save/finish editing, close every Inspector window (including Safari clients for the same installed context), then reopen normally. Verify B by its version/shell hash; all saved A drawings, counts, coordinates, notes and photo bytes remain intact. Close and cold-reopen B in Airplane Mode again. |
| Same-origin rollback | Exercise a reviewed older compatible web release only with synthetic data on the pilot origin. No forced app refresh or database downgrade; preserve backups. For an incompatible schema, use a forward fix instead. |

## Operating practice for the pilot user

- Open once online after installation. After that, use the same icon and keep the browser data. Downloaded app assets and the database are local, subject to OS storage policy; offline capability cannot be promised if site data is cleared, storage is evicted, or the device is lost.
- If the pilot web credential is changed or expires, authenticate again on the same origin while online. Do not clear site data to fix a login prompt. When connected and open, a verified update checks automatically on launch, foreground, reconnection and periodically. iOS may suspend the process when closed or backgrounded; no promised closed-app update. Complete and save work before a normal close-and-reopen. Never uninstall/reinstall to force a routine update.
- Save a separate `.iab` backup at the end of each inspection and before important updates or device changes, using a private Files location with an independent protected copy. Store reports separately; they cannot recover the draft. If the browser loses data, do not start a new inspection in the wrong storage profile before checking/recovering the backup.
- Use synthetic-only pilot until the actual device, local backups, access controls and field workflow pass. Cloud sync is outside this release. If real inspections require guaranteed cross-device recovery, design authenticated encrypted backup/sync instead of assuming this local-only PWA supplies it.

References: [Apple: add a website to Home Screen](https://support.apple.com/guide/iphone/open-as-web-app-iphea86e5236/27/ios/27), [WebKit: storage policy](https://webkit.org/blog/14403/updates-to-storage-policy/), [existing sealed web update guide](../apps/inspector/tool/offline/README.md).
