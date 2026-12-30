# Inspector Assistant 1.0.3+5 — deployment handoff

**Audience:** the trusted operator/agent who has the original Android signing material and authorized GitHub release access.

**Start with the tested code, not this documentation branch.** The implementation and complete release tooling are on [review/inspector-production-20261230](https://github.com/DavidGirges1/inspector-assistant/tree/review/inspector-production-20261230), exact [commit 04fee698d07c58ce97dfa17e90f6587b67143a3d](https://github.com/DavidGirges1/inspector-assistant/commit/04fee698d07c58ce97dfa17e90f6587b67143a3d), tree `55a17775c53fbc4665a0bbacf9b656582b03f836`. This documentation-only handoff branch is deliberately separate so the accepted source and release receipts remain pinned to that commit.

At the handoff, public GitHub Latest was still **v1.0.2+4**, main was `c5ef6505ffe8f745fc8e471e9777e1ad28df6899`, and no new production APK, tag or release had been published. Recheck remote refs and actual latest signed metadata before building. No other applications, VPS services or real inspection data were changed.

## 1. What was completed

- Material-inspired Flutter design and drawing-first responsive workbench: drawing register, numbered pins, supporting observation panel, search, editor, photo review/zoom, PDF/Word and independent local backup/restore.
- Professional report overhaul: linked drawing and observation registers; actual counts; landscape plan pages where appropriate; aligned note/location/photo evidence; circular numbered markers and deterministic leaders for overlapping/edge locations; exact normalized source anchors; DRAFT status and original evidence. A4 and Letter, editable Word, mixed Arabic/Latin, long notes and multiple photos were exercised using synthetic records.
- Update hardening: stable same-origin integrity-checked PWA shell, automatic staging and natural activation when all old clients close, safe interrupted download and prior-cache recovery; Android signed manifest/APK identity/version checks and staged-update lifecycle; release package validation and draft-first atomic promotion instructions.
- Existing source contracts, offline records, local backups, signing identities and distribution channels were preserved. No automated engineering judgment, report sign-off, team sync or cloud backup is implied.

## 2. Verification on the exact accepted tree

| Gate | Result |
| --- | --- |
| Flutter | 85 VM tests + 2 Chromium-specific tests = 87 passed; locked dependencies, static analyzer and formatting passed. |
| Release and packaging | 14 Python tests and actual JVM cryptographic receipt verifier passed; actual previous manifest signature and APK signer/hash verified. |
| UI | 42 actual normal-scale captures at four viewport sizes plus 11 at 200%; 8 selected-view captures; synthetic inspection only. |
| Marker geometry | 16 rotated/cropped/edge geometry checks. Observed anchor error 0.66–0.75 raster pixels and link center 1.38–1.46 pixels. Selected circle and overlapping pins were exercised in the real browser; backup bytes unchanged. |
| Reports | Actual populated A4/Letter PDF and editable Word (5 pages in small representative fixture), rendered and inspected. PDF links targeted the numbered findings and drawing sheets. Mixed-script physical line order and original Word note data checked. |
| Capacity | Actual 33.26 MB synthetic five-sheet/100-observation/300-photo job: restore/open 8.59 s; PDF 20.68 s (209 pages, 16.59 MB) and Word 17.12 s (11.26 MB), both downloaded in 37.81 s. Verified 300 ordered photo/caption associations, 100 PDF pin destinations and drawing backlinks, 105 Word bookmarks and 505 valid Word links. Cloud Chromium timing, not a field-device SLA. |
| Web update | Genuine published v1.0.2+4 to exact candidate: 7/7 strict worker checks; rejected interruption, recovered previous shell, safe verified waiting with active/frozen/sole clients, activated after all clients closed, cold offline reopened with one clean cache and byte-identical inspection backup. Future interruption/retry rehearsal passed desktop and mobile (including 200%). |
| Stable web ZIP | Built from the exact reviewed source; localhost 127.0.0.1:7357 is retained. Tested old-to-new archive on same origin and browser profile, stopped server, cold reopened offline, original backup identical. |
| Production native build and install | **Blocked / not claimed.** Existing Android signing and manifest keys, authorized release access and a real installed-device acceptance are required. No unsigned APK was distributed. |

The owner received a private engineering evidence archive (SHA-256 `8e8ef6e281dcfdbc1b629e1b0248f789085fc5873a9063ee226125906c417d95`, 4,006,027 bytes) with source, real before/after screenshots, PDFs/DOCX, receipts and operator instructions. The verified standalone review web ZIP is 12,450,403 bytes, SHA-256 `fb4b11c60ebf6cb7b733f5f58c85992056941dff778dd7ea5b53ed94b10b4e93`. Request the handoff ZIP from the owner if exact full visual/test artifacts are needed. The Git repository contains the complete implementation, tests and reproducible release scripts; it does not contain private signing material or customer files.

## 3. Trusted operator: deploy in this order

1. Clone the repository and check out the **exact accepted revision**:

   ```sh
   git clone https://github.com/DavidGirges1/inspector-assistant.git
   cd inspector-assistant
   git switch --detach 04fee698d07c58ce97dfa17e90f6587b67143a3d
   git rev-parse HEAD
   git rev-parse 'HEAD^{tree}'
   git status --short
   ```

   Confirm version `1.0.3+5`, the tree above, clean status, and current real released version. If newer work or releases exist, reconcile and re-test before promoting anything; never overwrite a released tag.

2. Read [the pinned public-pilot handoff](https://github.com/DavidGirges1/inspector-assistant/blob/04fee698d07c58ce97dfa17e90f6587b67143a3d/docs/public-pilot-handoff.md) and [release automation runbook](https://github.com/DavidGirges1/inspector-assistant/blob/04fee698d07c58ce97dfa17e90f6587b67143a3d/ops/release/README.md). The existing app package is `com.inspectorassistant.inspector_assistant`; preserve original APK signing certificate and existing P-256 signed-manifest identity. Do not create a replacement key or send signing material in chat/Git/logs. Compare public fingerprints listed in the pinned handoff and the live manifest.

3. On the trusted signing host, run the documented **github-pilot** packager (or the manual GitHub Actions channel only if the original securely provisioned signing inputs exist). Staging creates a correctly signed APK, matching ECDSA manifest/signature, sealed web ZIP and checksum inventory. All five assets must refer to the same exact candidate and correct higher build number. Do not assume that path-only secrets from a different machine work on hosted CI.

4. Test the signed APK on an authorized older production-signed installation, using synthetic notes/photos and an independent backup. Check in-place installation, exact package/certificate continuity, preserved findings/photos/locations, cold offline reopen, and normal Android installer consent. Test update detection/download in a controlled staging setup; don't move public Latest just to try it. Test native camera/permissions and accessibility on intended engineer devices before field use.

5. Stage a draft GitHub release from the verified candidate tag, download and verify all five staged assets with the existing verifier, recheck previous live signed baseline, then promote the complete draft to Latest only when device acceptance passes. Verify unauthenticated live manifest and signature, exact APK bytes, tag/commit verification and actual in-app upgrade afterward. Record all operator results. If a native rollout fails, use the runbook's higher-version forward-fix rather than an uninstall/downgrade; preserve drafts.

6. If separately deploying the Contabo web preview, use only its [dedicated loopback runbook](https://github.com/DavidGirges1/inspector-assistant/blob/04fee698d07c58ce97dfa17e90f6587b67143a3d/ops/contabo-preview/README.md). No shared nginx reload, new public DNS, or other application/DB changes. A downloaded standalone web ZIP upgrade requires fetching and launching the new archive on the same origin, unlike a served PWA's automatic same-origin shell staging.

**Release decision:** All locally achievable implementation and synthetic acceptance gates passed. The handoff is ready for the original signer and deployment operator, not evidence of a published 1.0.3 release or validated field-device installation.
