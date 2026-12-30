import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:inspector_assistant/report/inspection_report.dart';
import 'package:inspector_assistant/report/report_data.dart';

typedef _Prep = Future<PreparedDraft> Function(
  ReportFileFormat,
  ReportPaper,
  void Function(int, int),
);

final _bytes = Uint8List.fromList([1, 2, 3, 4]);
final _file = (bytes: _bytes, markedSheets: 2, observations: 3, photos: 1);

Future<void> _open(
  WidgetTester tester, {
  _Prep? prep,
  Future<bool> Function(ReportFileFormat, Uint8List)? save,
  Size size = const Size(1100, 800),
  double scale = 1,
}) async {
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            child: const Text('Open export'),
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => ReportExportDialog(
                drawingName: 'Synthetic east wing / drawing A-12, revised.pdf',
                prepareFile: prep ?? (_, _, _) async => _file,
                saveFile: save ?? (_, _) async => true,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open export'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label);
  await t.ensureVisible(target);
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('keyboard can select editable Word without a pointer', (
    tester,
  ) async {
    ReportFileFormat? selected;
    await _open(
      tester,
      prep: (format, _, _) async {
        selected = format;
        return _file;
      },
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await _tap(tester, 'Prepare draft');
    expect(selected, ReportFileFormat.word);
    expect(find.text('Save DOCX'), findsOneWidget);
  });

  testWidgets('a failed save keeps exactly the prepared bytes for retry', (
    tester,
  ) async {
    final attempts = <Uint8List>[];
    var prepares = 0;
    await _open(
      tester,
      prep: (_, _, _) async {
        prepares++;
        return _file;
      },
      save: (_, bytes) async {
        attempts.add(bytes);
        if (attempts.length == 1) {
          throw StateError('Synthetic file destination failure');
        }
        return true;
      },
    );
    await _tap(tester, 'Prepare draft');
    await _tap(tester, 'Save PDF');
    expect(find.textContaining('Could not save the file'), findsOneWidget);
    expect(find.text('Draft report saved.'), findsNothing);
    await _tap(tester, 'Save PDF');
    expect(prepares, 1);
    expect(attempts.length, 2);
    expect(identical(attempts.first, attempts.last), isTrue);
    expect(find.text('Draft report saved.'), findsOneWidget);
  });

  testWidgets(
    'file is generated first; save only runs on explicit confirmation',
    (tester) async {
      final preparedWith = <(ReportFileFormat, ReportPaper)>[];
      final saved = <(ReportFileFormat, Uint8List)>[];
      await _open(
        tester,
        prep: (format, paper, _) async {
          preparedWith.add((format, paper));
          return _file;
        },
        save: (format, contents) async {
          saved.add((format, contents));
          return true;
        },
      );
      expect(find.textContaining('Back up inspection (.iab)'), findsOneWidget);
      await _tap(tester, 'Editable Word');
      await _tap(tester, 'US Letter');
      await _tap(tester, 'Prepare draft');
      expect(preparedWith, [(ReportFileFormat.word, ReportPaper.letter)]);
      expect(saved, isEmpty);
      expect(find.text('Draft ready to save'), findsOneWidget);
      expect(find.textContaining('2 marked sheets'), findsOneWidget);
      expect(find.textContaining('3 observations'), findsOneWidget);
      expect(find.textContaining('1 photo'), findsOneWidget);
      expect(find.textContaining('US Letter'), findsOneWidget);
      await _tap(tester, 'Save DOCX');
      expect(saved.single.$1, ReportFileFormat.word);
      expect(identical(saved.single.$2, _bytes), isTrue);
      expect(find.byType(ReportExportDialog), findsNothing);
      expect(find.text('Draft report saved.'), findsOneWidget);
    },
  );

  testWidgets(
    'changing format or paper invalidates stale bytes; reviewing unchanged options does not regenerate',
    (tester) async {
      var calls = 0;
      await _open(
        tester,
        prep: (_, _, _) async {
          calls++;
          return _file;
        },
      );
      await _tap(tester, 'Prepare draft');
      await _tap(tester, 'Change options');
      await _tap(tester, 'Review draft');
      expect(calls, 1);
      await _tap(tester, 'Change options');
      await _tap(tester, 'Editable Word');
      expect(find.text('Save DOCX'), findsNothing);
      await _tap(tester, 'Prepare draft');
      expect(calls, 2);
      expect(find.text('Save DOCX'), findsOneWidget);
      await _tap(tester, 'Change options');
      await _tap(tester, 'US Letter');
      expect(find.text('Prepare draft'), findsOneWidget);
      expect(find.text('Review draft'), findsNothing);
    },
  );

  testWidgets(
    'progress/close guard reflect actual work; errors clear on retry and cancelled save retains the prepared file',
    (tester) async {
      final gate = Completer<PreparedDraft>();
      late void Function(int, int) progress;
      var fail = true;
      var saves = 0;
      await _open(
        tester,
        prep: (_, _, update) {
          progress = update;
          if (fail) {
            fail = false;
            return gate.future;
          }
          return Future.value(_file);
        },
        save: (_, _) async => ++saves != 1,
      );
      await tester.tap(find.text('Prepare draft'));
      await tester.pump();
      progress(1, 2);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.5,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Close'))
            .onPressed,
        isNull,
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(ReportExportDialog), findsOneWidget);
      gate.completeError(const FormatException('One photo cannot be read.'));
      await tester.pumpAndSettle();
      expect(find.text('One photo cannot be read.'), findsOneWidget);
      await _tap(tester, 'Prepare draft');
      expect(find.text('One photo cannot be read.'), findsNothing);
      await _tap(tester, 'Save PDF');
      expect(
        find.text('Nothing was saved. The draft is still ready.'),
        findsOneWidget,
      );
      expect(find.byType(ReportExportDialog), findsOneWidget);
      await _tap(tester, 'Save PDF');
      expect(saves, 2);
      expect(find.byType(ReportExportDialog), findsNothing);
    },
  );

  testWidgets(
    '320-wide large-type dialog can scroll every control while its primary action remains visible',
    (tester) async {
      await _open(tester, size: const Size(320, 568), scale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('Prepare draft').hitTestable(), findsOneWidget);
      await _tap(tester, 'Editable Word');
      await _tap(tester, 'US Letter');
      await _tap(tester, 'Prepare draft');
      expect(find.text('Save DOCX').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'Close');
      expect(find.byType(ReportExportDialog), findsNothing);
    },
  );
}
