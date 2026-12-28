# Field capture acceptance check

Generate a private temporary input set with `python3 tests/field_fixture.py /path/to/empty/folder`. The files are synthetic; no third-party drawing, inspection, or photo is needed. Run on the exact build being released. Record commit, platform, viewport and whether each case passed, failed, or was not run. Using a second browser profile proves isolation, **not** backup or recovery.

1. Open `training-sheet.pdf` on a phone-sized viewport. Sheet 1 is 480 × 320 with its cross at normalized (0.25, 0.25). Tap the cross, write one short note **without a title**, attach `orange.png` and `blue.png`, then save. Check both photos and the note in that one pin. Repeat on a desktop viewport.
2. Sheet 2 has /Rotate 90 and a nonzero crop origin. Its cross must be at (0.75, 0.25) in the displayed cropped page. Add a photo-only note. Zoom, pan, resize and reopen the same draft: each pin must stay on its original cross and page, not the same screen coordinates. Where a keyboard or accessible control is provided, check that it doesn't change the anchor.
3. Disconnect **after loading** the app. Edit the first note; remove the orange photo and leave blue. Dismiss and reopen the note in the current session. Then close the tab and relaunch the same URL offline in the **same** browser profile. Record warm-session save and cold offline relaunch as separate results. A shell that loads but loses photos or cannot render the PDF is not a pass.
4. Reopen with connectivity. Check page, pin number, last text and the surviving exact photo. Then import the same filename again: it must create a separate inspection without inheriting first-file notes. Do not clear the profile to simulate a restart.
5. On builds with reports, add a multi-page note, a note with no photo, a photo-only note and two photos under one pin. Open the actual exported file(s) and verify complete text, both images, grouping, page breaks and no invented title or engineering judgment. Report preview alone doesn't verify export. Customer-data use additionally requires tested recovery and appropriate identity and access controls.

A missing native-device test, failed import, reload that succeeds only with network, or absent export stays open rather than inferred from a unit test.

## Local recovery

6. From a saved draft, use **Draft options** → **Back up inspection**. Check the original PDF and photo bytes, including order, against the saved .iab. Cancel deletion and confirm nothing changes. Then delete only the synthetic test copy. Restore offline, close the tab, reopen the same origin and compare all restored evidence. Repeat the import to confirm the copies are independent.
7. Test a truncated backup and a valid backup on a device with insufficient storage. No partial inspection should remain. Check a photo-only point, filenames in another script and non-consecutive pin numbers. Test on a physical device before using the workflow in the field.

The automated test in `apps/inspector/tool/offline/test_report_downloads.py` exercises offline backup, deletion, restore, reload and repeated exports on synthetic data. Run it against a sealed build. It does not simulate native camera permissions or storage exhaustion.
