# Android update regression

The production-private and Play channels have separate native bridges. Private APK updates require a valid signed manifest, the installed package/current signer, a strictly newer build, exact file size and SHA-256, and Android installer consent. The automatic check is foreground-only; no background install or forced restart. Cached APKs are reverified against the signed artifact before reuse and again before the OS installer opens. Inspection notes and photos are not written by the updater.

From `apps/inspector`:

```sh
flutter test test/update_manifest_test.dart test/android_updater_test.dart
# Genuine JVM crypto + file checks against the same source used by private Android:
OUT=$(mktemp -d)
javac -d "$OUT" android/app/src/private/java/com/inspectorassistant/inspector_assistant/PrivateUpdateArtifact.java tool/android_update/PrivateUpdateArtifactTest.java
java -cp "$OUT" com.inspectorassistant.inspector_assistant.PrivateUpdateArtifactTest
```

An optional pair of arguments (`manifest.json manifest.json.sig`) to the JVM test verifies the exact released v1.0.2+4 artifact manifest with its independently extracted, public enrolled P-256 key. No production signing secrets are needed. The Flutter tests exercise the native method-channel contract using synthetic platform responses; JVM tests exercise the real cryptographic and file verifier. Neither constitutes a successful Android build or physical-device installer rehearsal. Before release, verify the exact APK signature and manifest, run same-key upgrade on a real private-channel device with synthetic notes/photos, interrupt/retry download, test permission rejection/grant/canceled installation, and verify the data on relaunch. Test the Play flavor through its authorized internal testing account/track separately; it must not declare private installer permission.
