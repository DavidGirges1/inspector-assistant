# Development plan

## Product contract

The first user is a structural engineer comparing a drawing with site conditions in a new or existing building. The recipient is typically a contractor. Optimize total time from site arrival to a reviewed, shareable report.

- Keep the main path short. Select a drawing location, enter free text, optionally attach photos, finish. Support photo-only drafts. Never require or generate an observation title. Suggestions must stay optional.
- Treat plans, elevations and sections as supplied PDF pages. No geometry reconstruction is needed. Keep original files unchanged.
- A repeated observation is new evidence. Reuse text and assign a different UUID. Store the one-based page and normalized x/y in the displayed page rectangle, measured from the top left. Zoom and viewport size do not enter stored coordinates.
- A visit can eventually span several sheets and buildings within a project. The current client uses a single PDF per local draft. Each server inspection belongs to one building. Group multiple inspections for a project-level report if needed.
- The planned company hierarchy is company → project → building → visits and drawing revisions. Each revision stays available with its original pins. Reinspection adds dated evidence without overwriting a previous visit.
- Professional English is the default report language. The engineer reviews all findings, severity, recommendations and optional repair estimates before issue. No automated engineering judgments.

## International use

Keep text Unicode throughout. Use UTC instants with an IANA project time zone and format site dates in that zone. Store locale independently of country, with explicit units and currency when relevant. Separate user interface language from report language. Move UI strings to Flutter localization resources before adding languages. Test English and Arabic text, RTL layouts, non-Latin filenames, A4 and Letter exports, and visits spanning a daylight-saving transition. No country, hosting region or currency is assumed. Plan region selection, retention, deletion and tenant backups before using customer data.

## Implementation sequence

| Order | Deliverable | Evidence required |
| --- | --- | --- |
| 1 | Make local capture reliable | Test phone, tablet and desktop. Verify pin accuracy on rotated and cropped PDFs, dense or overlapping pins, app termination during capture, camera permission refusal, low storage and large files. Add recoverable drafts, local backup and inspection deletion. |
| 2 | Generate the first report offline | Render a cover letter, numbered plans, then notes, location crops and photos grouped by pin. Link PDF numbers both ways. Export editable DOCX from the same reviewed data. Absent photos and long notes must paginate correctly. No observation titles. |
| 3 | Run the first supervised pilot | Rehearse with synthetic data and compare against the engineer's current workflow. Keep a parallel record until recovery and export are verified. |
| 4 | Connect team workspaces | Add authentication, verified membership, invitations, role checks and access tests. Implement project, building, revision and inspection selection. Use private object storage with scoped access for PDFs and photos. |
| 5 | Synchronize and collaborate | Commit local changes and an outbox entry together. Deduplicate by operation ID. Send photo uploads separately with retry and checksum. Conflicting edits preserve both versions for explicit review. Test two engineers editing offline and reconnecting in reverse order. |
| 6 | Issue and revisit | Freeze the report snapshot and numbering at issue. Add follow-up visits, before/after evidence and engineer-controlled closure. Evaluate contractor uploads with the pilot team. |

The PostgreSQL composite keys reject cross-company associations. They do not authorize reads or writes. Keep the API free of inspection data endpoints until membership checks and negative tests exist. The local app currently has one user per device, no sync and no encryption layer of its own. Benchmark the current SQLite blobs before scaling. Move full-sized photos and drawings to managed files with transactional references if needed.

## Pilot scorecard

Baseline reported by the engineer is 60–90 minutes on site plus 15–30 minutes preparing the report. These are initial test targets, not measured results.

1. Prepare five synthetic PDF sheets, including a rotated page. Add 100 points and 300 representative photos across pages. Include similar notes, a point with no photo and multiple photos on one point.
2. Time ten repeated notes. Aim for a median under ten seconds per point excluding photography. Compare full visit time as well as report preparation.
3. Disconnect after opening the project. Force-close after a confirmed save. Reopen, check every photo and note against its original point and verify that no acknowledged changes are lost. Test cold offline startup separately on each platform.
4. After export is implemented, aim for under three minutes from reviewed draft to both outputs. Have the contractor locate five findings in the PDF and printout without coaching.
5. Record platform, time, errors and exact friction. Decide whether to expand the pilot based on actual time saved and repeat usage.

### Synthetic capacity result

A private 100-observation, 227-photo run produced a 135-page PDF in 420 seconds on cloud desktop Chromium. It preserved all photo-to-pin mappings but initially split 29 captions from their images. The fixed A4 and Letter serializers retained all mappings and kept captions with their photos, and a separate small mobile-width browser smoke passed both exports and a cold offline reopen. The 128 MiB source and 64 MiB processed-image limits each rejected their oversized synthetic case without changing the draft. The three-minute target, physical-device behavior, and 300-photo pilot check remain unverified. Preserve originals; don’t simply raise the limits or rely on reports as backups.

On 21 December a sealed release build on desktop Chromium 158 completed four consecutive downloads from one offline tab: PDF (14.89 s), editable Word (14.64 s), PDF (14.71 s) and editable Word (14.77 s). The test added two typed observations and three ordinary synthetic photographs, then reloaded while disconnected. The files preserved each note, ordered photo/caption, correct rotation and no private EXIF/GPS. That result covers ordinary photographs, not a field phone or the 227-photo benchmark. A larger follow-up opened a 40.25 MB, 100-observation, 227-photo synthetic draft but one run did not reach the PDF download button before its 240-second test deadline. Do not claim a three-minute report or field readiness from these results.

To repeat the everyday-photo test from `apps/inspector`, use `CHROMIUM_PATH=/path/to/chromium python3 tool/offline/test_report_downloads.py build/web` against the sealed build. The synthetic test requires Python Playwright, PyMuPDF and Pillow.

### Offline pilot update, 28 December 2026

The web client now supports local .iab backup and restore, independent draft copies, confirmed deletion, page navigation, zoom buttons and full-screen photo review. Backups preserve originals and are unencrypted. Review [the verification record](verification.md) before testing.

To repeat the large synthetic test with Python 3, PyMuPDF and Pillow, run from the project root using an empty directory outside the repository.

1. Run `python3 tests/capacity_fixture.py /private/test-directory`.
2. Open the sealed app, wait for the offline cache, disconnect, restore `capacity.iab` and open its 100 observations.
3. Time export from the first press of **Export report** through the second completed download. Use A4 and save the two files as `bulk.pdf` and `bulk.docx` in the same private directory. Record the time to restore separately.
4. Run `python3 tests/capacity_fixture.py /private/test-directory --check`. The check covers the 99 typed notes, one photo-only pin, all 300 images, PDF caption grouping, links and Word media order. Also review both files visually in the contractor’s software.

The patterned 1600 × 1200 JPEGs distinguish every image and expose ordering errors. They do not represent the codec mix, resolution, memory pressure or capture time of a physical phone.

## Decisions to validate with the engineer

- Should general site photos have their own gallery? What needs to appear in the report?
- Should issued numbers run across all sheets or restart per level? Local numbering is provisional.
- Can one finding be anchored on a plan and elevation? How should a new drawing revision be reviewed?
- Is a configurable cover letter sufficient, or must an existing Word template be imported?
- Are arrows, freehand lines or areas essential during the first visit? Prioritize after observing actual use.
