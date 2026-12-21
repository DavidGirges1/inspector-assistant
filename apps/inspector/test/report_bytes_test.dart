import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:inspector_assistant/report/report_data.dart';
import 'package:inspector_assistant/report/report_pdf.dart';
import 'package:inspector_assistant/report/report_word.dart';

ReportRaster tile(int red, int green, int blue) {
  final pixels = img.Image(width: 80, height: 45);
  img.fill(pixels, color: img.ColorRgb8(red, green, blue));
  return ReportRaster(img.encodeJpg(pixels), 80, 45);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sheet = tile(240, 240, 240),
      crop = tile(210, 210, 210),
      first = tile(10, 100, 175),
      second = tile(130, 20, 60);
  final report = ReportSnapshot(
    'North wing & elevation.pdf',
    DateTime.utc(2026, 12, 18),
    [ReportSheet(1, sheet), ReportSheet(3, sheet)],
    [
      ReportFinding(
        1,
        1,
        .25,
        .5,
        'Joint <A> & steel\nReinspect on visit two.',
        crop,
        [first, second],
      ),
      ReportFinding(2, 3, .85, .14, '', crop, [second]),
      ReportFinding(3, 3, 0, 1, 'ملاحظة من المهندس', crop, []),
    ],
  );
  test('DOCX contains all editable pin notes, links and their assigned actual images', () {
    final archive = ZipDecoder().decodeBytes(
      writeReportWord(report, ReportPaper.a4),
    );
    final xml = utf8.decode(archive.findFile('word/document.xml')!.content);
    expect(xml, contains('Joint &lt;A&gt; &amp; steel'));
    expect(xml, contains('Reinspect on visit two.'));
    expect(xml, contains('ملاحظة من المهندس'));
    expect(xml, contains('Photographic record; no written note.'));
    for (final label in ['Photo 1A', 'Photo 1B', 'Photo 2A']) {
      expect(xml, contains(label));
    }
    expect(xml.indexOf('Photo 1B'), lessThan(xml.indexOf('Photo 2A')));
    expect(xml, contains('w:anchor="Sheet3"'));
    expect(xml, contains('w:name="Pin1"'));
    expect(
      archive.findFile('word/media/image4.jpg')!.content,
      orderedEquals(first.jpeg),
    );
    expect(
      archive.findFile('word/media/image5.jpg')!.content,
      orderedEquals(second.jpeg),
    );
    expect(xml, isNot(contains('Photo 3A')));
    expect(xml, isNot(contains('Observation title')));
    expect(
      utf8.decode(archive.findFile('word/_rels/document.xml.rels')!.content),
      isNot(contains('TargetMode="External"')),
    );
  });
  test(
    'Letter and A4 have distinct OOXML dimensions; photo lettering passes Z',
    () {
      final a = ZipDecoder().decodeBytes(
        writeReportWord(report, ReportPaper.letter),
      );
      expect(
        utf8.decode(a.findFile('word/document.xml')!.content),
        contains('w:w="12240" w:h="15840"'),
      );
      expect(photoLabel(7, 26), 'Photo 7AA');
    },
  );
  test('A photo caption stays on the page with its picture', () async {
    // Native unit tests do not register the host path-provider plugin.
    final originalCache = Pdfrx.cacheDirectoryPath;
    final cache = await Directory.systemTemp.createTemp('inspector-report-');
    Pdfrx.cacheDirectoryPath = cache.path;
    addTearDown(() async {
      Pdfrx.cacheDirectoryPath = originalCache;
      await cache.delete(recursive: true);
    });
    await pdfrxFlutterInitialize();
    final font = await rootBundle.load('assets/report/DejaVuSans.ttf');
    final paged = ReportSnapshot(
      'Sheet.pdf',
      DateTime.utc(2026),
      [ReportSheet(1, sheet)],
      [
        ReportFinding(
          1,
          1,
          .5,
          .5,
          'Joint condition at the marked point.',
          crop,
          [first, second, tile(255, 0, 255)],
        ),
      ],
    );

    for (final paper in ReportPaper.values) {
      final file = await PdfDocument.openData(
        await writeReportPdf(paged, paper, font),
      );
      try {
        final captions = <int>[], pictures = <int>[];
        for (final page in file.pages) {
          if ((await page.loadText())?.fullText.contains('Photo 1C') ?? false) {
            captions.add(page.pageNumber);
          }
          // Only the third photo is magenta. Check the rendered page, not PDF metadata.
          final rendered = await page.render(
            width: 240,
            height: 320,
            fullWidth: 240,
            fullHeight: 320,
          );
          expect(rendered, isNotNull);
          try {
            final pixels = rendered!.pixels;
            var magenta = 0;
            for (var i = 0; i < pixels.length; i += 4) {
              if (pixels[i] > 220 &&
                  pixels[i + 1] < 40 &&
                  pixels[i + 2] > 220) {
                magenta++;
              }
            }
            if (magenta > 50) pictures.add(page.pageNumber);
          } finally {
            rendered?.dispose();
          }
        }
        expect(captions, hasLength(1), reason: paper.name);
        expect(pictures, equals(captions), reason: paper.name);
      } finally {
        await file.dispose();
      }
    }
  });
  test('Canonical note bytes with illegal XML characters fail rather than disappear', () {
    final bad = ReportSnapshot(
      'drawing.pdf',
      DateTime.utc(2026),
      [ReportSheet(1, sheet)],
      [ReportFinding(1, 1, .5, .5, 'A\u0003B', crop, [])],
    );
    expect(() => writeReportWord(bad, ReportPaper.a4), throwsFormatException);
  });
  test(
    'Real PDF bytes for both page sizes using the bundled offline font',
    () async {
      final font = await rootBundle.load('assets/report/DejaVuSans.ttf');
      for (final paper in ReportPaper.values) {
        final bytes = await writeReportPdf(report, paper, font);
        expect(ascii.decode(Uint8List.sublistView(bytes, 0, 5)), '%PDF-');
        expect(latin1.decode(bytes), contains('%%EOF'));
      }
    },
  );
}
