import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/main.dart';
import 'package:inspector_assistant/store.dart';
import 'package:inspector_assistant/updates/updater.dart';
import 'package:material_ui/material_ui.dart';

class _SyntheticRegister extends SiteStore {
  _SyntheticRegister(this.rows) : super(NativeDatabase.memory());
  final List<DrawingEntry> rows;

  @override
  Future<List<DrawingEntry>> libraryEntries() async => rows;

  @override
  Future<EditorDraft?> latestEditorDraft({
    bool awaitingCameraOnly = false,
  }) async => null;
}

/// Presentation tests intentionally drive the public state contract only.
/// Platform-specific tests verify the native and service-worker transitions.
class _StateUpdater extends AppUpdater {
  _StateUpdater({
    required this.channel,
    required this.status,
    required this.offlineReady,
    this.busy = false,
    this.error,
  });

  @override
  final String channel;
  @override
  UpdateStatus status;
  @override
  bool offlineReady;
  @override
  bool busy;
  @override
  bool postponed = false;
  @override
  bool applying = false;
  @override
  String? error;
  @override
  String get offlineLabel => offlineReady ? 'Offline ready' : 'Not cached';
  @override
  String get installedVersion => '1.0.2+4';
  @override
  String? get availableVersion => '1.0.3+5';
  @override
  String? get releaseNotes => 'A signed synthetic test release.';
  @override
  double? progress = .6;

  int manualChecks = 0;
  int downloads = 0;
  int applies = 0;

  void emit() => notifyListeners();

  @override
  Future<void> initialize() async {}
  @override
  Future<void> checkForUpdates({bool manual = false}) async {
    if (manual) {
      manualChecks++;
      postponed = false;
    }
    error = null;
    emit();
  }

  @override
  Future<void> downloadUpdate() async {
    downloads++;
    error = null;
    status = UpdateStatus.downloading;
    emit();
  }

  @override
  Future<void> applyUpdate() async {
    applies++;
    applying = true;
    error = null;
    emit();
  }

  @override
  void setBusy(bool value) {
    busy = value;
    emit();
  }

  @override
  void postponeUpdate() {
    postponed = true;
    emit();
  }

  @override
  void clearError() {
    error = null;
    emit();
  }
}

Future<void> _open(
  WidgetTester tester,
  _StateUpdater updater, {
  double width = 390,
  double height = 844,
  double scale = 1,
  bool populated = false,
}) async {
  final store = _SyntheticRegister(
    populated
        ? [
            (drawing: (id: 'north1-test', name: 'North bay.pdf'), count: 3),
            (drawing: (id: 'south2-test', name: 'South bay.pdf'), count: 2),
          ]
        : [],
  );
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(updater.dispose);
  addTearDown(store.close);
  await tester.pumpWidget(InspectorApp(store: store, updater: updater));
  await tester.pumpAndSettle();
}

Future<void> _details(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('Device status: $label'));
  await tester.pumpAndSettle();
  expect(find.text('Device status'), findsOneWidget);
}

void main() {
  testWidgets('initial web cache is not called an update or postponable', (
    tester,
  ) async {
    final updater = _StateUpdater(
      channel: 'web',
      status: UpdateStatus.downloading,
      offlineReady: false,
    );
    await _open(tester, updater, width: 320, height: 700, scale: 2);
    final heading = find.text('Preparing offline access');
    await tester.ensureVisible(heading);
    await tester.pumpAndSettle();
    expect(heading, findsOneWidget);
    expect(find.text('Downloading update'), findsNothing);
    expect(find.text('Later'), findsNothing);
    expect(find.text('Hide progress'), findsNothing);
    expect(find.text('Import PDF'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _details(tester, 'Not cached');
    final check = tester.widget<TextButton>(
      find.ancestor(
        of: find.text('Check for updates'),
        matching: find.byType(TextButton),
      ),
    );
    expect(check.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a staged web release needs close and reopen, never fake restart',
    (tester) async {
      final updater = _StateUpdater(
        channel: 'web',
        status: UpdateStatus.readyToInstall,
        offlineReady: true,
      );
      await _open(tester, updater);
      expect(find.text('Update ready'), findsOneWidget);
      expect(
        find.textContaining('Close every Inspector tab or window'),
        findsOneWidget,
      );
      expect(find.text('Restart to update'), findsNothing);
      expect(find.text('Install update'), findsNothing);
      await tester.ensureVisible(find.text('Later'));
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(updater.postponed, isTrue);
      expect(find.text('Update ready'), findsNothing);
      await _details(tester, 'Offline ready · Update postponed');
      expect(find.text('Update ready'), findsOneWidget);
      expect(find.text('Postponed for this session.'), findsOneWidget);
      expect(
        find.textContaining('Saved drafts stay on this device'),
        findsOneWidget,
      );
      final check = find.text('Check for updates');
      await tester.ensureVisible(check);
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(updater.manualChecks, 1);
      expect(updater.postponed, isFalse);
      expect(updater.applies, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a failed first cache has visible actual error and retry', (
    tester,
  ) async {
    final updater = _StateUpdater(
      channel: 'web',
      status: UpdateStatus.error,
      offlineReady: false,
      error: 'Offline cache did not finish. Reconnect to try again.',
    );
    await _open(tester, updater, width: 320, height: 700, scale: 2);
    expect(find.text('Offline access not ready'), findsOneWidget);
    expect(find.text(updater.error!), findsOneWidget);
    expect(find.text('Later'), findsNothing);
    final retry = find.text('Retry');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(updater.manualChecks, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'native permission error, blocked install and preparation are explicit',
    (tester) async {
      final updater = _StateUpdater(
        channel: 'private',
        status: UpdateStatus.readyToInstall,
        offlineReady: true,
        busy: true,
        error: 'Allow installs in Android settings, then tap Install update again.',
      );
      await _open(tester, updater, populated: true);
      expect(find.text(updater.error!), findsOneWidget);
      final blocked = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('Save edits first'),
          matching: find.byType(TextButton),
        ),
      );
      expect(blocked.onPressed, isNull);
      updater.setBusy(false);
      await tester.pumpAndSettle();
      final install = find.text('Install update');
      await tester.ensureVisible(install);
      await tester.tap(install);
      // An indeterminate progress animation is expected while the OS installer
      // is being prepared; do not pumpAndSettle that state.
      await tester.pump(const Duration(milliseconds: 150));
      expect(updater.applies, 1);
      expect(find.text('Preparing installer'), findsOneWidget);
      expect(find.text('Later'), findsNothing);
      final import = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Import PDF'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(import.onPressed, isNull);
      final restore = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('Restore backup'),
          matching: find.byType(TextButton),
        ),
      );
      expect(restore.onPressed, isNull);
      updater.applying = false;
      updater.error = 'Installer was closed. The current app is unchanged.';
      updater.emit();
      await tester.pumpAndSettle();
      expect(find.text(updater.error!), findsOneWidget);
      final reenabled = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Import PDF'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(reenabled.onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unsupported and cached web status never claim latest release', (
    tester,
  ) async {
    final unsupported = _StateUpdater(
      channel: 'web',
      status: UpdateStatus.unsupported,
      offlineReady: false,
    );
    await _open(tester, unsupported);
    await _details(tester, 'Offline access unavailable');
    expect(find.text('Updates unavailable in this build'), findsOneWidget);
    expect(find.text('Check for updates'), findsNothing);
    expect(find.text('Up to date'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    unsupported.status = UpdateStatus.upToDate;
    unsupported.offlineReady = true;
    unsupported.emit();
    await tester.pumpAndSettle();
    await _details(tester, 'Offline ready');
    expect(find.text('Installed release ready'), findsOneWidget);
    expect(find.text('Up to date'), findsNothing);
  });

  testWidgets('download ticks and Later preserve search focus and query', (
    tester,
  ) async {
    final updater = _StateUpdater(
      channel: 'private',
      status: UpdateStatus.available,
      offlineReady: true,
    );
    await _open(tester, updater, populated: true);
    final search = find.byKey(const ValueKey('register-search'));
    await tester.enterText(search, 'North');
    await tester.pumpAndSettle();
    expect(find.text('North bay.pdf'), findsOneWidget);
    expect(find.text('South bay.pdf'), findsNothing);
    final input = tester.widget<EditableText>(find.byType(EditableText));
    expect(input.focusNode.hasFocus, isTrue);
    updater.status = UpdateStatus.downloading;
    updater.progress = .8;
    updater.emit();
    await tester.pumpAndSettle();
    final next = tester.widget<EditableText>(find.byType(EditableText));
    expect(next.focusNode, same(input.focusNode));
    expect(next.focusNode.hasFocus, isTrue);
    expect(next.controller.text, 'North');
    expect(find.text('Hide progress'), findsOneWidget);
    await tester.ensureVisible(find.text('Hide progress'));
    await tester.tap(find.text('Hide progress'));
    await tester.pumpAndSettle();
    expect(updater.postponed, isTrue);
    expect(updater.status, UpdateStatus.downloading);
    expect(find.text('North bay.pdf'), findsOneWidget);
    expect(find.text('South bay.pdf'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
