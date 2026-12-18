# Inspector Assistant

An offline-first inspection tool for structural engineers. Pick a location on a drawing, write the observation, then attach photos. The pin number connects the notes and evidence. There is no title field.

**Development status** — local prototype. Use synthetic files. No accounts, cloud backup, collaboration or report export yet. The Flutter app works independently of the API.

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
4. Check the photos and text against the original point. Clearing browser storage or app data removes the drafts.

The app uses Drift and SQLite on-device. The web build supports local edits after loading. Offline browser startup, multi-tab editing and recovery from storage eviction remain unverified.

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

PostgreSQL 17 initializes the schema on first creation of the named volume. Existing volumes retain their data. Apply subsequent migration scripts explicitly. Only the API is published, on loopback. The API currently exposes liveness and database readiness. Readiness returns 503 without a configured database and initial schema.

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
