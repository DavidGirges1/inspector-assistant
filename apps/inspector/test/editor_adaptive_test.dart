import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/editor.dart';
import 'package:inspector_assistant/store.dart';
import 'package:material_ui/material_ui.dart';

const _point = (id: 'point-4', number: 4, page: 2, x: .5, y: .4, note: '');
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aacAAAAASUVORK5CYII=',
);

class _CaptureStore extends SiteStore {
  _CaptureStore({int photos = 0}) : super(NativeDatabase.memory()) {
    for (var i = 0; i < photos; i++) {
      evidence.add((id: 'photo-${i + 1}', bytes: _pixel));
    }
  }
  final evidence = <Photo>[];
  final writes = <String>[];
  var removed = false;
  @override
  Future<List<Photo>> photos(String pin) async => List.of(evidence);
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
  Future<void> save(
    String drawing,
    Pin pin,
    String note, {
    int? expectedRev,
  }) async {
    writes.add(note);
  }

  @override
  Future<void> saveAndDetach(
    String drawing,
    Pin pin,
    String note,
    String photoId,
  ) async {
    evidence.removeWhere((p) => p.id == photoId);
  }

  @override
  Future<void> remove(String pin) async {
    evidence.clear();
    removed = true;
  }
}

Future<void> _open(
  WidgetTester tester,
  _CaptureStore store, {
  double scale = 1,
  bool reducedMotion = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: reducedMotion,
        ),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showModalBottomSheet<String>(
              context: context,
              isScrollControlled: true,
              isDismissible: false,
              enableDrag: false,
              useSafeArea: true,
              builder: (_) => NoteEditor(
                store: store,
                drawing: 'synthetic',
                pin: _point,
                recent: const ['Check again after rain.'],
              ),
            ),
            child: const Text('Open point'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open point'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a hardware modified Enter finishes without replacing the note', (
    tester,
  ) async {
    final db = _CaptureStore();
    addTearDown(db.close);
    await _open(tester, db);
    const note = 'Joint A\nFollow-up required.';
    await tester.enterText(find.byType(TextField), note);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Open point'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(db.writes.last, note);
  });

  testWidgets(
    'order, keyboard photo navigation and confirmed removal preserve the other photo',
    (tester) async {
      final db = _CaptureStore(photos: 2);
      addTearDown(db.close);
      await _open(tester, db);
      expect(find.text('Saved on this device'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('View photo 1 of 2'));
      await tester.pumpAndSettle();
      expect(find.text('Photo 1 of 2'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('Photo 2 of 2'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove photo 1'));
      await tester.pumpAndSettle();
      expect(find.text('Remove photo 1 from this point?'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(db.evidence.map((p) => p.id), ['photo-2']);
      expect(db.removed, isFalse);
      await tester.tap(find.bySemanticsLabel('View photo 1 of 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove photo 1'));
      await tester.pumpAndSettle();
      expect(
        find.text('Remove the only photo and its empty observation?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(db.evidence.map((p) => p.id), ['photo-2']);
      expect(db.removed, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final viewport in const [Size(320, 600), Size(1280, 850)]) {
    testWidgets(
      'photo fit, accessible zoom and navigation reset at $viewport',
      (tester) async {
        final db = _CaptureStore(photos: 2);
        addTearDown(db.close);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = viewport;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        await _open(
          tester,
          db,
          scale: viewport.width < 400 ? 2 : 1,
          reducedMotion: true,
        );
        await tester.ensureVisible(find.bySemanticsLabel('View photo 1 of 2'));
        await tester.tap(find.bySemanticsLabel('View photo 1 of 2'));
        await tester.pumpAndSettle();
        final viewer = find.byType(InteractiveViewer);
        final imageFinder = find.byWidgetPredicate(
          (w) => w is Image && w.semanticLabel == 'Photo 1 for observation 4',
        );
        final photo = tester.widget<Image>(imageFinder);
        expect(photo.fit, BoxFit.contain);
        expect(photo.image, isA<MemoryImage>()); // no thumbnail resizing
        expect((photo.image as MemoryImage).bytes, db.evidence[0].bytes);
        expect(tester.getSize(imageFinder), tester.getSize(viewer));
        TransformationController transform() =>
            tester.widget<InteractiveViewer>(viewer).transformationController!;
        expect(transform().value.isIdentity(), isTrue);
        for (final control in [
          'Zoom in',
          'Zoom out',
          'Fit photo',
          'Close photo',
        ]) {
          final button = find.byTooltip(control);
          expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
          expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        }
        await tester.tap(find.byTooltip('Zoom in'));
        await tester.pumpAndSettle();
        expect(transform().value.getMaxScaleOnAxis(), closeTo(1.5, .001));
        await tester.sendKeyEvent(LogicalKeyboardKey.equal);
        await tester.pumpAndSettle();
        expect(transform().value.getMaxScaleOnAxis(), closeTo(2.25, .001));
        await tester.tap(find.byTooltip('Zoom out'));
        await tester.pumpAndSettle();
        expect(transform().value.getMaxScaleOnAxis(), closeTo(1.5, .001));
        await tester.tap(find.byTooltip('Fit photo'));
        await tester.pumpAndSettle();
        expect(transform().value.isIdentity(), isTrue);
        await tester.tap(find.byTooltip('Zoom in'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Next photo'));
        await tester.pumpAndSettle();
        expect(find.text('Photo 2 of 2'), findsOneWidget);
        expect(transform().value.isIdentity(), isTrue);
        await tester.tap(find.byTooltip('Zoom in'));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(find.text('Photo 1 of 2'), findsOneWidget);
        expect(transform().value.isIdentity(), isTrue);
        await tester.tap(find.byTooltip('Close photo'));
        await tester.pumpAndSettle();
        expect(db.evidence.map((p) => p.id), ['photo-1', 'photo-2']);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('narrow IME and 200% type keep the draft and Done reachable', (
    tester,
  ) async {
    final db = _CaptureStore();
    addTearDown(db.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await _open(tester, db, scale: 2);
    const note = 'Recheck the joint beside the east stair.';
    await tester.enterText(find.byType(TextField), note);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(320, 600);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      note,
    );
    await tester.ensureVisible(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Open point'), findsOneWidget);
    expect(db.writes.last, note);
    expect(tester.takeException(), isNull);
  });
}
