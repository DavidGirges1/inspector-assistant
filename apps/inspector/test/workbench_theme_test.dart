import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/inspection_theme.dart';
import 'package:inspector_assistant/main.dart';
import 'package:inspector_assistant/store.dart';
import 'package:inspector_assistant/updates/updater.dart';
import 'package:material_ui/material_ui.dart';

class _EmptyRegister extends SiteStore {
  _EmptyRegister() : super(NativeDatabase.memory());
  @override
  Future<List<DrawingEntry>> libraryEntries() async => [];
  @override
  Future<EditorDraft?> latestEditorDraft({
    bool awaitingCameraOnly = false,
  }) async => null;
}

class _FakeUpdater extends AppUpdater {
  _FakeUpdater(this.status, {this.busy = false});
  @override
  UpdateStatus status;
  @override
  bool busy;
  @override
  bool postponed = false;
  @override
  bool get offlineReady => false;
  @override
  String get offlineLabel => 'Offline cache not ready';
  @override
  String get installedVersion => '';
  @override
  String get channel => 'local';
  @override
  String? get availableVersion => null;
  @override
  String? get releaseNotes => null;
  @override
  double? get progress => .5;
  @override
  String? get error => null;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> checkForUpdates({bool manual = false}) async {}
  @override
  Future<void> downloadUpdate() async {}
  @override
  Future<void> applyUpdate() async {}
  @override
  void setBusy(bool value) {
    busy = value;
    notifyListeners();
  }

  @override
  void postponeUpdate() {
    postponed = true;
    notifyListeners();
  }

  @override
  void clearError() {}
}

void main() {
  test('base text, actions and their containers meet contrast thresholds', () {
    final colors = inspectionTheme().colorScheme;
    double ratio(Color a, Color b) {
      final first = a.computeLuminance();
      final second = b.computeLuminance();
      return (math.max(first, second) + .05) / (math.min(first, second) + .05);
    }

    for (final pair in [
      (colors.onSurface, colors.surface),
      (colors.onSurfaceVariant, colors.surfaceContainerLow),
      (colors.primary, colors.surface),
      (colors.onPrimary, colors.primary),
      (colors.onPrimaryContainer, colors.primaryContainer),
      (colors.error, colors.surface),
    ]) {
      expect(ratio(pair.$1, pair.$2), greaterThanOrEqualTo(4.5));
    }
    expect(ratio(colors.outline, colors.surface), greaterThanOrEqualTo(3));
  });

  testWidgets(
    'update waits for edits; Later returns to the same narrow register',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final store = _EmptyRegister();
      final updater = _FakeUpdater(UpdateStatus.readyToInstall, busy: true);
      addTearDown(updater.dispose);
      addTearDown(store.close);
      await tester.pumpWidget(InspectorApp(store: store, updater: updater));
      await tester.pumpAndSettle();
      expect(find.text('Update ready'), findsOneWidget);
      expect(find.textContaining('new version'), findsNothing);
      final action = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('Save edits first'),
          matching: find.byType(TextButton),
        ),
      );
      expect(action.onPressed, isNull);
      await tester.ensureVisible(find.text('Later'));
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(updater.postponed, isTrue);
      expect(find.text('Update ready'), findsNothing);
      expect(find.text('Import PDF'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
