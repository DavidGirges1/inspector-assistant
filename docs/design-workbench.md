# Inspection workbench

A field engineer records a location on a plan, an observation in their own words
or photos alone, and supporting evidence. The number on the plan is the number
in the register, editor and draft report. The interface must never infer a
diagnosis, severity, recommendation, approval or sign-off from that number.

## Decisions that shape the screens

| Task | Design choice | Keep this behavior |
| --- | --- | --- |
| Open the correct drawing | A local drawing register, not a dashboard. Filename, independent draft reference and observation total identify the row. Import is the primary action. | Importing a drawing again creates a separate draft. Restore never overwrites the original. All counts come from the local store. |
| Locate and revisit an observation | The plan is the main work surface; a supporting register shares the window when there is room and is summoned when a fixed second pane would squeeze the drawing. | A pin, including one on a rotated/cropped sheet, retains its page and normalized coordinates. Overlapping points remain selectable. |
| Capture evidence | A single observation field, optional recent notes, and an ordered photo strip. A numbered header anchors the editor to the drawing. | Text-only and photo-only observations are valid. Keep actual save, failure and interrupted-edit behavior legible. Done must not silently discard changes. |
| Hand off the record | PDF is a fixed-layout draft and Word an editable draft. Preparing an artifact is distinct from handing it to the device file picker. | Generate from the saved snapshot; keep the drawing, pin numbers, ordered evidence and existing DRAFT labeling. A report is not a restorable backup. |
| Protect a local draft | Recovery, storage and update information appear with the action they affect. | An .iab can contain original photo metadata, is unencrypted, and must be kept private. Destructive actions require explicit confirmation. No cloud/sync claims. |

## Material decisions

- **Plan first.** Use the [canonical supporting-pane pattern](https://m3.material.io/foundations/layout/canonical-layouts) instead of stretching a phone modal or a list across a workstation. Changing width changes placement, not what a record means.
- **Records are rows, not feature cards.** Follow the [Material list guidance](https://m3.material.io/components/lists/guidelines). Make the full record accessible and put secondary commands in its named menu.
- **Measure the available window.** [Flutter adaptive guidance](https://docs.flutter.dev/ui/adaptive-responsive/best-practices) and [input guidance](https://docs.flutter.dev/ui/adaptive-responsive/input) distinguish touch, larger text, keyboard and resizable windows; a wide screen does not prove a mouse is present.
- **Meaningful motion only.** Keep Flutter's built-in route and Ink responses. No continuous animation, decorative parallax or animated counters compete with a static drawing.
- **Light field surfaces.** The app is deliberately light. Paper is `#F5F7F9`, work surfaces are white, text `#172E3C` and actions `#17528A`. Warning, error and selection have text or icon cues as well as color. This is not a measured claim about legibility in direct sunlight.
- **Type and targets.** Material's sans-serif text hierarchy is used throughout. The sealed web package bundles its UI font. A locally packaged, licensed DejaVu Sans fallback renders Arabic drawing names and observations that Roboto does not cover; the interface itself remains English. Controls can grow for multiline text, with 48 logical pixels as the standard touch-target minimum. Expanded layouts preserve useful line lengths.
- **Product identity.** The original [plan and point mark](../design/inspection-mark.svg) replaces the framework placeholder. The point inside an architectural corner refers to the actual task, not a certification mark.

## Anti-slop review

Used the written [Unslop UI v2 checklist](https://github.com/felipebasurto/unslop-ui/blob/main/skills/unslop-ui/SKILL.md) (Felipe Basurto, MIT; reviewed blob `7e62cca0cf16fdfee4d6a98daa2780a087e8d908`) for the final interface review. It is guidance, not a Flutter validator; no third-party design scripts or new UI dependencies were installed.

| Review lens | Application |
| --- | --- |
| U3/U4/U7: redundant copy | Remove marketing exposition and repeated input directions. Keep format distinctions, real errors and local-data warnings. |
| U9/U27: truth in status | Only display measurements from the current record, actual cache status and confirmed local operations. Keep installed version out of the main task. |
| U18/U25/U32: alignment and grouping | Align filenames and counts in a register; keep navigation and zoom with the plan, and evidence actions with the editor. |
| U31/U33: action priority and usable work area | The active stage has one clear primary action. At narrow widths the drawing, editor and export controls receive space in turn. |
| U35/U36: selection and recovery | Make rows operable as rows. Keep the register, editor and return path stable; only genuine destructive or ambiguous operations need extra choices. |

## Engineer review walkthrough

Use the [private preview launcher](../apps/inspector/tool/private_preview/README.md) included with the sealed review bundle. It is a local review tool, not an installer, backend service or deployment recipe. The accompanying synthetic North bay sample has two drawing sheets, three observations and one photograph.

1. **Open a draft.** In the drawing register, restore the supplied sample. Inspect its filename, draft reference and observation count. A separately restored copy must not overwrite the original.
2. **Navigate the plan.** Open the drawing, find an existing numbered observation, then return to the same plan. Switch between its two pages. On a wide screen, hide and restore the supporting register. On a narrow one, use its named observations control. Search by note text, pin number or page.
3. **Record evidence.** Tap the sheet where the evidence belongs, or use the register's place-by-position command when using a keyboard. Record a note or attach a photo without text. Reuse a previous note without inventing a new title. Review the photo and finish with Done. The visible number must match the pin, register and exported report.
4. **Review handoff.** Choose PDF or editable Word and a paper size. Prepare, compare the count of marked sheets and observations, then save and open the resulting file. The app cannot verify that the receiver has reviewed or signed the report.
5. **Reopen locally.** From the drawing row, save an independent .iab backup. Wait for the app to indicate offline readiness. Close and reopen using the same browser profile and address without a network. Restore a copy of the synthetic backup and check the notes and original media. Do not try this with an irreplaceable file.

## Limits before field use

This is a private, synthetic-data review candidate. The local Flutter screens do
not authenticate users to the optional API, synchronize multiple devices or back
up to a server. Never infer a successful file save from the browser accepting a
download. Retain independent evidence of every issued inspection record.

A production field handoff still requires testing with the intended engineers,
physical phone/tablet and keyboard/screen-reader combinations, a licensed
native build, actual camera and file pickers, low storage, abrupt termination,
daylight conditions and the organization's report review/sign-off process.
