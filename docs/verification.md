# Inspector Assistant • Private web pilot

28 December 2026 · [Source used for the web build](https://github.com/DavidGirges1/inspector-assistant/commit/a26c320ef3a29e2d84928a0cfc3d3abd7ed67cda)

## What is ready

The offline web workflow can be rehearsed with synthetic files in a private browser profile. The downloadable app includes a Python 3 loopback launcher, startup instructions and a sample backup with a generated photo. The launcher binds to the local computer. There is no public deployment. The GitHub changes are on a separate branch.

| Journey | Result and evidence |
| --- | --- |
| 1. Start a draft | Passed. Opened the sample and separately imported a two-page test PDF twice. Identical filenames produced independent drafts. |
| 2. Locate an observation | Passed. In a 390 × 844 Chromium viewport, points on the normal and rotated, cropped sheets were within 0.003 of each expected normalized coordinate. Page and zoom buttons worked. |
| 3. Capture evidence | Passed. Saved notes, photo-only evidence and multiple photos per pin. The editor supports optional note reuse. The larger preview keeps the observation and page visible. |
| 4. Correct a record | Passed. Removed the first photo offline and verified the remaining original bytes. Tested cancellation and recovery from simulated failed saves. |
| 5. Recover a draft | Passed. Backed up, cancelled deletion, deleted, restored offline and reopened in the same profile. Verified exact original drawing and photo bytes, ordering, note text and independent identifiers. Corruption and an invalid page left no partial copy in database tests. |
| 6. Export and review | Passed. The restored draft exported PDF, Word, PDF and Word offline in 7.05, 4.22, 3.98 and 5.17 seconds. The test inspected actual files for note text, ordered captions, image orientation and removal of test EXIF/GPS data. The separate walkthrough includes the two-pin example documents. |

## Five-sheet capacity run

The final sealed release in desktop Chromium 156 downloaded both A4 files offline in **125.5 seconds** from the first export action. The 33.26 MB input had five pages, 100 findings and 300 distinct synthetic JPEGs. Restore and capture time are excluded. The export-only target is 180 seconds.

| Output | Seconds | File inspection |
| --- | ---: | --- |
| PDF | 60.6 | 206 pages and 200 links. All 300 photos matched the numbered captions on their pages. |
| Editable Word | 64.9 | 405 media entries including five plans and 100 crops. The 300 photos and captions were in order. |

Both files contained the 99 typed observations. The remaining point was photo-only. One earlier run of the final build was interrupted by process termination during Word preparation. The complete rerun passed the file checks. Treat this as a single successful measurement with test patterns. It does not establish a typical field time or reliable behavior under a device storage limit.

## Other checks

- Flutter 3.50.3 and Dart 3.14.3. Static analysis and formatting passed. All 27 local tests passed. The two browser-only tests passed separately in Chromium.
- The sealed release started from the extracted download and reloaded offline. A separate service worker fixture tested a stopped server, rejected updates and activation of an intact update. All seven package tests passed.
- The .NET 10 release build and locked restore passed without warnings after updating Microsoft.Bcl.Cryptography. NuGet reported no known vulnerable packages in the dependency graph at test time.
- PostgreSQL 17 and a disposable identity provider passed the existing API integration suite. Cases included company boundaries, revoked membership, retries, Unicode notes, building visits and scoped pins. No external accounts were used.

## Limits before field use

- Use synthetic files. The app stores local drafts in one browser profile and origin. Manual .iab backups contain original metadata and are unencrypted. Report exports cannot restore an inspection.
- Test physical phones and tablets, camera denial, storage exhaustion, abrupt termination, overlapping pins and offline reopening on the intended devices. Browser resizing required refitting or zooming the sheet in one test. A phone-width viewport does not exercise a native camera or mobile keyboard.
- A keyboard-only and screen-reader audit remains open, especially for selecting a drawing coordinate. Test Arabic layouts and report text with the intended users. Confirm the cover letter, numbering policy and site time zone before issuing documents.
- Team sign-in, project selection in the client, synchronization, remote backup and issued-report history remain separate roadmap work. The optional API stays disconnected.
- A supervised comparison against the engineer’s workflow and contractor review are still required. Retain the existing field record during any pilot.
