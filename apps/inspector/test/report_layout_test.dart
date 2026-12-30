import 'dart:io';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/backup.dart';
import 'package:inspector_assistant/report/report_data.dart';
import 'package:inspector_assistant/report/report_pdf.dart';
import 'package:inspector_assistant/report/report_snapshot.dart';
import 'package:inspector_assistant/report/report_word.dart';
import 'package:inspector_assistant/store.dart';
import 'package:pdfrx/pdfrx.dart';

ReportRaster tile(int width, int height, int r, int g, int b) {
  final pixels = img.Image(width: width, height: height);
  img.fill(pixels, color: img.ColorRgb8(r, g, b));
  return ReportRaster(img.encodeJpg(pixels), width, height);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory cache;
  String? previousCache;
  setUpAll(() async {
    cache = await Directory.systemTemp.createTemp('report-layout-');
    previousCache = Pdfrx.cacheDirectoryPath;
    Pdfrx.cacheDirectoryPath = cache.path;
    await pdfrxFlutterInitialize();
  });
  tearDownAll(() async {
    Pdfrx.cacheDirectoryPath = previousCache;
    await cache.delete(recursive: true);
  });

  test('real PDF links follow rendered badge bounds on aspect-oriented drawing pages', () async {
    final font = await rootBundle.load('assets/report/DejaVuSans.ttf');
    final sheet = tile(300, 200, 240, 240, 240);
    final crop = tile(150, 90, 220, 220, 220);
    final report = ReportSnapshot(
      'Synthetic plan.pdf',
      DateTime.utc(2026, 12, 30),
      [ReportSheet(1, sheet)],
      [
        ReportFinding(
          1,
          1,
          .0,
          .0,
          'One separate note.',
          crop,
          [],
          marker: const ReportMarkerBounds(.2, .25, .08, .12),
        ),
        ReportFinding(
          2,
          1,
          .8,
          .8,
          'Another separate note.',
          crop,
          [],
          marker: const ReportMarkerBounds(.6, .55, .08, .12),
        ),
      ],
    );
    for (final paper in ReportPaper.values) {
      final pdf = await PdfDocument.openData(
        await writeReportPdf(report, paper, font),
      );
      try {
        expect(
          pdf.pages.length,
          3,
          reason: 'compact text-only records can share one page',
        );
        final planPage = pdf.pages[1];
        expect(planPage.width, greaterThan(planPage.height));
        final coverPage = pdf.pages.first;
        expect(coverPage.width, lessThan(coverPage.height));
        final links = await planPage.loadLinks(enableAutoLinkDetection: false);
        expect(links.length, 2);
        final rects = links.map((link) => link.rects.single).toList()
          ..sort((a, b) => a.left.compareTo(b.left));
        final imageWidth = math.min(
          planPage.width - 52,
          (planPage.height - 52 - 122) * 1.5,
        );
        expect(rects[0].width, closeTo(.08 * imageWidth, .8));
        expect(rects[1].left - rects[0].left, closeTo(.4 * imageWidth, .8));
        expect(rects[0].top - rects[1].top, closeTo(.3 * imageWidth / 1.5, .8));
        expect(links.every((l) => l.dest?.pageNumber == 3), isTrue);
        expect(
          (await pdf.pages[2].loadLinks(enableAutoLinkDetection: false))
              .every((l) => l.dest?.pageNumber == 2),
          isTrue,
        );
        for (final page in pdf.pages) {
          expect(
            (await page.loadText())!.fullText,
            contains('DRAFT FOR REVIEW'),
          );
        }
      } finally {
        await pdf.dispose();
      }
    }
  });

  test('long source notes, ordered evidence and every cover register entry survive pagination', () async {
    final font = await rootBundle.load('assets/report/DejaVuSans.ttf');
    final raster = tile(120, 80, 240, 240, 240);
    final photo = tile(80, 60, 180, 190, 200);
    final notes = [
      for (var i = 1; i <= 125; i++)
        'Line ${i.toString().padLeft(3, '0')}: Original observation on drawing. ملاحظة من المهندس',
    ];
    final arabicFirst = 'ملاحظة من المهندس Grid B-2. Verification marker ABC.';
    final mixedWrap = [
      'FIRST-WRAP بداية النص.',
      for (var i = 0; i < 24; i++)
        'A longer mixed source sentence رقم $i preserves the order.',
      'LAST-WRAP نهاية النص.',
    ].join(' ');
    final report = ReportSnapshot(
      'Synthetic mixed note.pdf',
      DateTime.utc(2026, 12, 30),
      [ReportSheet(1, raster)],
      [
        ReportFinding(1, 1, .5, .5, notes.join('\n'), raster, [
          photo,
          photo,
          photo,
        ]),
        for (var i = 2; i <= 17; i++)
          ReportFinding(i, 1, .5, .5, 'Written note $i', raster, []),
        ReportFinding(18, 1, .5, .5, arabicFirst, raster, []),
        ReportFinding(19, 1, .5, .5, mixedWrap, raster, []),
      ],
    );
    final bytes = await writeReportPdf(report, ReportPaper.a4, font);
    final output = Platform.environment['INSPECTOR_SYNTHETIC_REPORT_OUTPUT'];
    if (output != null) {
      final root = Directory(output);
      await root.create(recursive: true);
      await File('${root.path}/mixed-pagination.pdf').writeAsBytes(bytes);
    }
    final pdf = await PdfDocument.openData(bytes);
    try {
      final texts = <String>[];
      for (final page in pdf.pages) {
        texts.add((await page.loadText())!.fullText);
      }
      final text = texts.join('\n');
      for (var i = 1; i <= 125; i++) {
        expect(text, contains('Line ${i.toString().padLeft(3, '0')}:'));
      }
      expect(text, contains('Verification marker ABC'));
      expect(text, contains('Grid'));
      expect(text, anyOf(contains('B-2'), contains('-2B')));
      expect(text, contains('ملاحظة'));
      expect(text, contains('المهندس'));
      expect(text.indexOf('FIRST-WRAP'), greaterThanOrEqualTo(0));
      expect(
        text.indexOf('LAST-WRAP'),
        greaterThan(text.indexOf('FIRST-WRAP')),
      );
      expect(text, contains('Photo 1A'));
      expect(text, contains('Photo 1B'));
      expect(text, contains('Photo 1C'));
      expect(text.indexOf('Photo 1A'), lessThan(text.indexOf('Photo 1B')));
      expect(text.indexOf('Photo 1B'), lessThan(text.indexOf('Photo 1C')));
      for (var i = 2; i <= 17; i++) {
        expect(text, contains('Written note $i'));
      }
      expect(texts.every((t) => t.contains('DRAFT FOR REVIEW')), isTrue);
    } finally {
      await pdf.dispose();
    }
  });

  test('generate actual matched synthetic examples from a committed local inspection', () async {
    final store = SiteStore(NativeDatabase.memory());
    addTearDown(store.close);
    final provided = Platform.environment['INSPECTOR_SYNTHETIC_REPORT_FIXTURE'];
    final Drawing drawing;
    if (provided != null) {
      drawing = await restoreBackup(
        store,
        await File(provided).readAsBytes(),
        countPages: (bytes) async {
          final pdf = await PdfDocument.openData(bytes);
          try {
            return pdf.pages.length;
          } finally {
            await pdf.dispose();
          }
        },
      );
    } else {
      drawing = await store.importPdf(
        'North bay - synthetic inspection.pdf',
        Uint8List.sublistView(
          await rootBundle.load('assets/training-sheet.pdf'),
        ),
      );
      final pins = [
        (
          id: 'p1',
          number: 1,
          page: 1,
          x: .24,
          y: .42,
          note: 'Recorded surface marking; refer to the attached synthetic detail.',
        ),
        (
          id: 'p2',
          number: 2,
          page: 1,
          x: .75,
          y: .64,
          note: 'Recorded position of the sample junction.',
        ),
        (id: 'p3', number: 3, page: 2, x: .43, y: .59, note: ''),
      ];
      for (final pin in pins) {
        await store.save(drawing.id, pin, pin.note);
      }
      await store.attach('p1', (
        id: 'photo-one',
        bytes: tile(900, 600, 150, 160, 170).jpeg,
      ));
      await store.attach('p3', (
        id: 'photo-two',
        bytes: tile(600, 900, 120, 140, 160).jpeg,
      ));
    }
    final report = await readInspectionReport(store, drawing);
    final font = await rootBundle.load('assets/report/DejaVuSans.ttf');
    final output = Platform.environment['INSPECTOR_SYNTHETIC_REPORT_OUTPUT'];
    for (final paper in ReportPaper.values) {
      final pdf = await writeReportPdf(report, paper, font);
      final word = writeReportWord(report, paper);
      if (output != null) {
        final root = Directory(output);
        await root.create(recursive: true);
        await File('${root.path}/inspection-${paper.name}.pdf')
            .writeAsBytes(pdf);
        await File('${root.path}/inspection-${paper.name}.docx')
            .writeAsBytes(word);
      }
      expect(pdf.length, lessThan(5 * 1024 * 1024));
      expect(word.length, lessThan(5 * 1024 * 1024));
      final rendered = await PdfDocument.openData(pdf);
      try {
        expect(rendered.pages.length, greaterThan(report.sheets.length));
      } finally {
        await rendered.dispose();
      }
    }
  });
}
