import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/report/report_data.dart';
import 'package:inspector_assistant/report/report_word.dart';

ReportRaster evidence(int width, int height, int color) {
  final source = img.Image(width: width, height: height);
  img.fill(source, color: img.ColorRgb8(color, 85, 130));
  return ReportRaster(img.encodeJpg(source), width, height);
}

void main() {
  final landscape = evidence(140, 90, 30), portrait = evidence(90, 140, 70);
  final crop = evidence(100, 60, 110), photo = evidence(60, 100, 190);
  final report = ReportSnapshot(
    'Drawing & section.pdf',
    DateTime.utc(2026, 12, 30),
    [ReportSheet(1, landscape), ReportSheet(2, portrait)],
    [
      ReportFinding(1, 1, .4, .4, 'ملاحظة A-1\nSteel & bolts <detail>', crop, [
        photo,
        landscape,
      ]),
      ReportFinding(2, 2, .7, .8, '', crop, [portrait]),
    ],
  );

  for (final paper in ReportPaper.values) {
    test(
      '${paper.name}: editable report structure, orientation, running draft labels and linked index',
      () {
        final file = ZipDecoder().decodeBytes(writeReportWord(report, paper));
        String read(String name) => utf8.decode(file.findFile(name)!.content);
        final xml = read('word/document.xml');
        final header = read('word/header.xml');
        final footer = read('word/footer.xml');
        expect(
          xml,
          contains('2 marked sheets  ·  2 observations  ·  3 photos'),
        );
        expect(xml, contains('Drawing index'));
        expect(xml, contains('Observation register'));
        expect(xml, contains('Observation excerpt'));
        expect(xml, contains('ملاحظة A-1'));
        expect(xml, contains('Steel &amp; bolts &lt;detail&gt;'));
        expect(xml, contains('Photographic record; no written note.'));
        expect(xml, contains('w:bidi'));
        expect(xml, contains('w:jc w:val="start"'));
        expect(header, contains('DRAFT / FOR REVIEW'));
        expect(footer, contains('w:instr="PAGE"'));
        expect(read('word/styles.xml'), contains('w:outlineLvl'));
        expect(
          xml,
          contains(
            paper == ReportPaper.a4
                ? 'w:w="16838" w:h="11906" w:orient="landscape"'
                : 'w:w="15840" w:h="12240" w:orient="landscape"',
          ),
        );
        expect(
          xml,
          contains(
            paper == ReportPaper.a4
                ? 'w:w="11906" w:h="16838"'
                : 'w:w="12240" w:h="15840"',
          ),
        );
        for (final name in ['Sheet1', 'Sheet2', 'Pin1', 'Pin2']) {
          expect(xml, contains('w:name="$name"'));
          expect(xml, contains('w:anchor="$name"'));
        }
        expect(
          xml,
          isNot(contains('w:br w:type="page"')),
        ); // findings flow naturally
        expect(
          read('word/_rels/document.xml.rels'),
          isNot(contains('TargetMode="External"')),
        );
        final media = file.files
            .where((f) => f.name.startsWith('word/media/'))
            .toList();
        expect(media, hasLength(7));
        expect(media[3].content, orderedEquals(photo.jpeg));
        expect(media[4].content, orderedEquals(landscape.jpeg));
        expect(media.last.content, orderedEquals(portrait.jpeg));
        // Each caption remains a real paragraph directly before its centered inline picture.
        for (final caption in ['Photo 1A', 'Photo 1B', 'Photo 2A']) {
          final captionParagraph =
              RegExp(
                    r'<w:p><w:pPr>[^<]*(?:.*?)</w:pPr>(?:.*?)</w:p>',
                    dotAll: true,
                  )
                  .allMatches(xml)
                  .firstWhere((m) => m.group(0)!.contains('>$caption</w:t>'));
          expect(captionParagraph.group(0), contains('<w:keepNext/>'));
          final next = xml.substring(captionParagraph.end);
          expect(next.startsWith('<w:p>'), isTrue);
          expect(
            next.substring(0, next.indexOf('</w:p>')),
            contains('descr="$caption"'),
          );
        }
      },
    );
  }
}
