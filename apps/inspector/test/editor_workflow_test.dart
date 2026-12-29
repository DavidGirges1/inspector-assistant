import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:inspector_assistant/editor.dart';
import 'package:inspector_assistant/main.dart';
import 'package:inspector_assistant/store.dart';

const pin = (id: 'note1', number: 1, page: 2, x: .45, y: .3, note: '');

class EditorStore extends SiteStore {
  EditorStore() : super(NativeDatabase.memory());
  Completer<void>? pending;
  Completer<List<Photo>>? opening;
  bool refuse = false;
  String? rejectNote;
  final saves = <String>[];

  @override
  Future<List<Photo>> photos(String pin) async =>
      opening == null ? [] : await opening!.future;
  @override
  Future<void> save(
    String drawing,
    Pin pin,
    String note, {
    int? expectedRev,
  }) async {
    final waiter = pending;
    if (waiter != null) await waiter.future;
    if (refuse || note == rejectNote) {
      throw StateError('Synthetic device storage failure');
    }
    saves.add(note);
  }

  @override
  Future<int?> pinRevision(String pinId) async => null;

  @override
  Future<void> saveEditorDraft({
    required String drawing,
    required Pin pin,
    required String note,
    bool awaitingCamera = false,
  }) async {}

  @override
  Future<void> clearEditorDraft(String pinId) async {}

  @override
  Future<EditorDraft?> latestEditorDraft({
    bool awaitingCameraOnly = false,
  }) async => null;

  @override
  Future<List<DrawingEntry>> libraryEntries() async => [];
}

Widget editing(EditorStore db, {List<String> recent = const []}) => MaterialApp(
  home: Scaffold(
    body: NoteEditor(
      store: db,
      drawing: 'synthetic',
      pin: pin,
      recent: recent,
      pickPhoto: (_) async => null,
    ),
  ),
);

void main() {
  testWidgets('first input connection opens editable after local photos load', (
    tester,
  ) async {
    final db = EditorStore()..opening = Completer<List<Photo>>();
    addTearDown(db.close);
    await tester.pumpWidget(editing(db));
    expect(find.byType(TextField), findsNothing);
    db.opening!.complete([]);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.autofocus, isTrue);
    expect(field.readOnly, isFalse);
    await tester.enterText(find.byType(TextField), 'Joint A');
    await tester.pumpAndSettle();
    expect(db.saves.last, 'Joint A');
  });
  testWidgets('reports a local save only after SQLite acknowledges it', (
    tester,
  ) async {
    final db = EditorStore();
    addTearDown(db.close);
    await tester.pumpWidget(editing(db));
    await tester.pumpAndSettle();
    db.pending = Completer<void>();
    await tester.enterText(find.byType(TextField), 'Surface stain');
    await tester.enterText(find.byType(TextField), 'Surface stain near window');
    await tester.pump();
    expect(find.text('Saving on this device…'), findsOneWidget);
    expect(find.text('Saved on this device'), findsNothing);
    db.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Saved on this device'), findsOneWidget);
    expect(db.saves.last, 'Surface stain near window');
  });

  testWidgets('shows failed storage clearly and preserves text for retry', (
    tester,
  ) async {
    final db = EditorStore()..refuse = true;
    addTearDown(db.close);
    await tester.pumpWidget(editing(db));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Check on return');
    await tester.pumpAndSettle();
    expect(find.textContaining('Not saved.'), findsOneWidget);
    expect(find.text('Saved on this device'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Check on return',
    );
    await tester.tap(find.text('Add photo'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not saved.'), findsOneWidget);
    expect(find.text('Saving on this device…'), findsNothing);
    db.refuse = false;
    await tester.tap(find.text('Retry save'));
    await tester.pumpAndSettle();
    expect(find.text('Saved on this device'), findsOneWidget);
  });

  testWidgets(
    'a committed earlier edit stays recoverable if the latest write fails',
    (tester) async {
      final db = EditorStore()
        ..pending = Completer<void>()
        ..rejectNote = 'Newest note';
      addTearDown(db.close);
      await tester.pumpWidget(editing(db));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'First note');
      await tester.enterText(find.byType(TextField), 'Newest note');
      db.pending!.complete();
      await tester.pumpAndSettle();
      expect(db.saves, ['First note']);
      expect(find.byTooltip('Delete observation'), findsOneWidget);
      expect(find.textContaining('Not saved.'), findsOneWidget);
    },
  );

  testWidgets(
    'an empty point is not saved; clearing a saved note requires confirmation',
    (tester) async {
      final db = EditorStore();
      addTearDown(db.close);
      await tester.pumpWidget(editing(db));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pumpAndSettle();
      expect(db.saves, isEmpty);
      await tester.enterText(find.byType(TextField), 'Keep this evidence');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(db.saves, ['Keep this evidence']);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(
        find.text('Remove this point and its last saved note?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Keep this evidence',
      );
      expect(db.saves, ['Keep this evidence']);
    },
  );

  testWidgets('reusing text is optional and does not require a title', (
    tester,
  ) async {
    final db = EditorStore();
    addTearDown(db.close);
    await tester.pumpWidget(editing(db, recent: ['Surface stain']));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Surface stain'), findsNothing);
    await tester.tap(find.text('Reuse a note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Surface stain'));
    await tester.pumpAndSettle();
    expect(db.saves.last, 'Surface stain');
  });

  testWidgets('small phone and desktop expose import and a real sample entry', (
    tester,
  ) async {
    final db = EditorStore();
    addTearDown(db.close);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.view.devicePixelRatio = 1;
    for (final width in [320.0, 768.0, 1440.0]) {
      tester.view.physicalSize = Size(width, 820);
      await tester.pumpWidget(InspectorApp(store: db));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Import PDF'), findsOneWidget);
      expect(find.text('Try a sample drawing'), findsOneWidget);
      expect(find.textContaining('Local drafts only.'), findsOneWidget);
    }
  });
}
