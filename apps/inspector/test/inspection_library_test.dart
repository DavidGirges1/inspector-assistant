import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/main.dart';
import 'package:inspector_assistant/store.dart';
import 'package:inspector_assistant/tab_guard.dart';
import 'package:inspector_assistant/updates/updater.dart';
import 'package:material_ui/material_ui.dart';

class _RegisterStore extends SiteStore {
  _RegisterStore(this.entries, {this.draft}) : super(NativeDatabase.memory());

  final List<DrawingEntry> entries;
  EditorDraft? draft;

  @override
  Future<List<DrawingEntry>> libraryEntries() async => List.of(entries);

  @override
  Future<EditorDraft?> latestEditorDraft({
    bool awaitingCameraOnly = false,
  }) async => awaitingCameraOnly ? null : draft;

  @override
  Future<void> clearEditorDraft(String pinId) async {
    if (draft?.id == pinId) draft = null;
  }

  @override
  Future<void> deleteDrawing(String id) async {
    entries.removeWhere((entry) => entry.drawing.id == id);
  }
}

class _UnavailableStore extends _RegisterStore {
  _UnavailableStore() : super([]);
  int attempts = 0;

  @override
  Future<Drawing> openSample(Uint8List bytes) async {
    attempts++;
    throw StateError('Synthetic storage unavailable');
  }

  @override
  Future<EditorDraft?> latestEditorDraft({
    bool awaitingCameraOnly = false,
  }) async {
    throw StateError('Synthetic storage unavailable');
  }
}

Future<void> _open(
  WidgetTester tester,
  _RegisterStore store, {
  required double width,
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(store.close);
  final guard = TabGuard();
  addTearDown(guard.dispose);
  final updater = AppUpdater.create();
  addTearDown(updater.dispose);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Library(store: store, tabGuard: guard, updater: updater),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'unavailable draft storage does not trap the user in a busy register',
    (tester) async {
      final store = _UnavailableStore();
      await _open(tester, store, width: 390);
      final sample = find.text('Try a sample drawing');
      for (var i = 1; i <= 2; i++) {
        await tester.ensureVisible(sample);
        await tester.tap(sample);
        await tester.pumpAndSettle();
        expect(store.attempts, i);
        expect(
          find.textContaining('Could not open this drawing'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'compact empty register exposes import, sample and restore with large text',
    (tester) async {
      await _open(tester, _RegisterStore([]), width: 320, scale: 2);
      for (final label in [
        'Import PDF',
        'Restore backup',
        'No drafts yet',
        'Try a sample drawing',
      ]) {
        final item = find.text(label);
        expect(item, findsOneWidget);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
      }
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'filters by filename or reference, sorts by real count, and clears without losing records',
    (tester) async {
      final store = _RegisterStore([
        (drawing: (id: 'f1c190-test', name: 'South slab.pdf'), count: 2),
        (drawing: (id: 'ac518e-test', name: 'North elevation.pdf'), count: 13),
      ]);
      await _open(tester, store, width: 1100);
      expect(
        tester.getTopLeft(find.text('South slab.pdf')).dy,
        lessThan(tester.getTopLeft(find.text('North elevation.pdf')).dy),
      );
      await tester.tap(find.byTooltip('Sort drawings'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('Most observations'),
          matching: find.byWidgetPredicate((w) => w is CheckedPopupMenuItem),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('North elevation.pdf')).dy,
        lessThan(tester.getTopLeft(find.text('South slab.pdf')).dy),
      );
      final input = find.byKey(const ValueKey('register-search'));
      await tester.enterText(input, 'AC518E');
      await tester.pumpAndSettle();
      expect(find.text('North elevation.pdf'), findsOneWidget);
      expect(find.text('South slab.pdf'), findsNothing);
      await tester.enterText(input, 'not here');
      await tester.pumpAndSettle();
      expect(find.text('No matching drawings'), findsOneWidget);
      await tester.tap(find.text('Clear search'));
      await tester.pumpAndSettle();
      expect(find.text('North elevation.pdf'), findsOneWidget);
      expect(find.text('South slab.pdf'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'destructive actions confirm the exact draft and preserve it on Cancel',
    (tester) async {
      final store = _RegisterStore([
        (drawing: (id: 'd0f000-first', name: 'East detail.pdf'), count: 1),
        (drawing: (id: 'd3e000-next', name: 'West detail.pdf'), count: 3),
      ]);
      await _open(tester, store, width: 390);
      await tester.tap(find.byTooltip('Draft options').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete draft'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('East detail.pdf'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(store.entries, hasLength(2));
      await tester.tap(find.byTooltip('Draft options').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete draft'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Delete draft'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('West detail.pdf'), findsOneWidget);
      expect(find.text('East detail.pdf'), findsNothing);
      expect(store.entries, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recoverable edit is only discarded after a second explicit action',
    (tester) async {
      final store = _RegisterStore(
        [],
        draft: (
          id: 'note-4',
          drawing: 'd0f000-test',
          pinId: 'note-4',
          number: 4,
          page: 2,
          x: .25,
          y: .72,
          note: 'Synthetic joint at grid C',
          awaitingCamera: false,
          updatedAt: 0,
        ),
      );
      await _open(tester, store, width: 834);
      expect(find.textContaining('Observation 4, page 2'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep edit'));
      await tester.pumpAndSettle();
      expect(store.draft, isNotNull);
      expect(find.text('Resume draft'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard edit'));
      await tester.pumpAndSettle();
      expect(store.draft, isNull);
      expect(find.text('Resume draft'), findsNothing);
    },
  );
}
