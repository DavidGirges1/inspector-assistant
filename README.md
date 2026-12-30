# Inspector Assistant

An offline-first inspection tool for structural engineers. Pick a location on a drawing, write the observation, then attach photos. The pin number connects the notes and evidence. There is no title field.

**Development status** — private web preview candidate. Use synthetic files only. The app captures observations and exports draft PDF and editable Word reports without an account. The optional workspace API is not connected to the Flutter client; there is no team sync or cloud backup.

See the [inspection workbench design and handoff notes](docs/design-workbench.md) for the field workflow, responsive layouts and review boundaries.

If you received the sealed private review ZIP, extract it and follow its **START-HERE.txt** or the [local launcher instructions](apps/inspector/tool/private_preview/README.md); the unpack-and-run preview does not require Flutter.

## Try it on the web

Install Flutter 3.50.3 (Dart 3.14.3) and Chrome. From the repository root run the following in a terminal, including Windows PowerShell.

```sh
cd apps/inspector
flutter pub get
dart tool/prepare_web.dart
flutter run -d chrome --web-port=7357
```

The setup script downloads a checksum-verified SQLite WebAssembly module and builds the Drift worker. Repeat it after dependency updates. The first setup needs internet access. Keep a consistent browser profile, origin and port to revisit data. For persistent testing in your everyday browser, run `flutter run -d web-server --web-hostname=127.0.0.1 --web-port=7357` and open [the local app](http://127.0.0.1:7357).

1. Import a test PDF with several pages. Each import starts a separate draft.
2. Tap a point. Type a note or reuse one from this inspection. Attach one or more sample photos and choose **Done**.
3. Zoom and scroll. Tap the pin or use the notes list to edit it. Reload the page and reopen the same draft.
4. Open **Export report** after a save. Prepare the report and save the PDF or editable Word document. Check the notes and photos against their numbered points. Report exports are not restorable draft backups.
5. Return to **On this device**. Open the draft’s three-dot menu and choose **Back up inspection** → **Save backup**. Check your downloads for the .iab file. Choose **Restore backup** to import it as a new independent draft. Compare the pins and photos with the original before you choose **Delete draft**.

**Backup scope.** One .iab file contains one unchanged PDF, saved observations, coordinates, numbers and original photo bytes in order. Original photos may contain GPS or other metadata. The file is unencrypted. Store it privately and only restore your own trusted backups. A checksum detects accidental damage. Restore assigns fresh internal IDs and leaves other drafts intact. The pilot supports up to 128 MiB of drawing and photo data, with up to 8 MiB for notes and other backup information. Available memory and device storage may impose lower limits. Use synthetic data only.

The app uses Drift and SQLite on-device. The sealed release can reopen in a tested browser profile after one online visit and completed shell cache. The development server does not install that cache. Drafts remain tied to the device or browser profile and origin; clearing app/site data removes them. Multi-tab editing, recovery from storage eviction, and native field use remain unverified. See the [private preview runbook](ops/contabo-preview/README.md).

## Run a native target

From `apps/inspector`, run `flutter doctor -v`, `flutter pub get` and `flutter devices`. Launch with `flutter run -d DEVICE_ID`, replacing DEVICE_ID with a device from that list. The repository includes platform runners for Android, iOS, Windows, macOS and Linux. Use an appropriate host and native toolchain. Building for Apple devices requires macOS and Xcode. Linux tests require Clang. Camera capture depends on the platform. Desktop users can attach existing files.

## Start the optional development backend

Use Docker Compose v2 from the repository root. Copy `.env.example` to `.env` and set a random alphanumeric POSTGRES_PASSWORD. Never commit this file.

```sh
docker compose up -d --build --wait
curl -f http://127.0.0.1:5267/health/live
curl -f http://127.0.0.1:5267/health/ready
docker compose exec -T db psql -U inspector -d inspector -v ON_ERROR_STOP=1 < tests/constraints.sql
docker compose down
```

In PowerShell use `curl.exe` and replace the SQL command with `Get-Content -Raw tests/constraints.sql | docker compose exec -T db psql -U inspector -d inspector -v ON_ERROR_STOP=1`.

PostgreSQL 17 initializes the schema on first creation of the named volume. Existing volumes retain their data. Apply subsequent migration scripts explicitly. Only the API is published, on loopback. By default the API exposes only liveness and readiness. Readiness returns 503 without a configured database and initial schema. The [opt-in workspace endpoints](server/WorkspaceTests/README.md) require a verified issuer and current database membership; they are not enabled for this preview.

## Checks

Run **Development checks** manually under GitHub Actions to check the API, Compose stack and Flutter web build. Pushes do not start paid runners automatically.

From the root, use the .NET 10 SDK.

```sh
dotnet restore --locked-mode
dotnet build -c Release --no-restore
cd apps/inspector
flutter pub get --enforce-lockfile
dart tool/prepare_web.dart
dart format --output=none --set-exit-if-changed lib tool test
flutter analyze --no-pub
flutter test --no-pub
flutter build web --no-pub --no-web-resources-cdn --no-wasm-dry-run
```

## Where to work

| Path | Responsibility |
| --- | --- |
| [apps/inspector/lib](apps/inspector/lib) | Drawing viewer, note editor and local storage |
| [server/Inspector.Api](server/Inspector.Api) | ASP.NET Core API and database health |
| [database](database) | PostgreSQL schema |
| [Development plan](docs/development.md) | Pilot criteria, data boundaries and next tasks |

Keep customer drawings, reports, signatures, photos, credentials and raw logs out of Git, tickets and screenshots. Use generated test data. Do not rely on this build for a live inspection.
