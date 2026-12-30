import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/report/report_markers.dart';
import 'package:inspector_assistant/report/report_snapshot.dart';
import 'package:inspector_assistant/store.dart';
import 'package:pdfrx/pdfrx.dart';

bool blue(img.Pixel p) => p.b > 110 && p.r < 65 && p.g < 120;
bool red(img.Pixel p) => p.r > 160 && p.g < 95 && p.b < 95;
bool white(img.Pixel p) => p.r > 220 && p.g > 220 && p.b > 220;

void verifySeparation(List<RasterMarker> markers, int width, int height) {
  for (var i = 0; i < markers.length; i++) {
    final a = markers[i];
    final rect = a.bounds(width, height);
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.left + rect.width, lessThanOrEqualTo(1.0000001));
    expect(rect.top + rect.height, lessThanOrEqualTo(1.0000001));
    for (final b in markers.skip(i + 1)) {
      final dx = a.x - b.x, dy = a.y - b.y;
      final gap = a.radius + b.radius + 5;
      expect(dx * dx + dy * dy, greaterThanOrEqualTo(gap * gap));
    }
  }
}

/// Ordinary PDF content in an offset (non-MediaBox) crop, rotated clockwise.
/// Red patch is at PDF units crop-relative (112,20), hence displayed (.25,.70).
Uint8List rotatedCroppedPlan() {
  const stream =
      '1 0 0 rg 124 42 16 16 re f\n0 0 0 RG 0.5 w 20 32 m 178 108 l S\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 140] /CropBox [20 30 180 110] /Rotate 90 /Resources << >> /Contents 4 0 R >>',
    '<< /Length ${ascii.encode(stream).length} >>\nstream\n${stream}endstream',
  ];
  final builder = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(ascii.encode(builder.toString()).length);
    builder.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = ascii.encode(builder.toString()).length;
  builder.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    builder.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  builder.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(builder.toString()));
}

// Optional synthetic visual evidence for the engineering review, disabled in
// ordinary tests. It never reads or writes inspection or production records.
void saveEvidence(String name, List<int> bytes) {
  final out = Platform.environment['INSPECTOR_MARKER_EVIDENCE'];
  if (out == null) return;
  Directory(out).createSync(recursive: true);
  File('$out/$name').writeAsBytesSync(bytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('circle sits at clear anchor; edge and coincident labels move with visible leaders', () {
    const anchors = [
      RasterAnchor('centre', 1, 540, 420),
      RasterAnchor('edge', 2, 0, 0),
      RasterAnchor('overlap1', 499, 200, 250),
      RasterAnchor('overlap2', 500, 200, 250),
    ];
    final markers = planReportMarkers(850, 600, anchors);
    expect(markers.first.displaced, isFalse);
    expect(markers.skip(1).every((m) => m.displaced), isTrue);
    verifySeparation(markers, 850, 600);
    final page = img.Image(width: 850, height: 600)
      ..clear(img.ColorRgb8(238, 238, 238));
    paintReportMarkers(page, markers);
    saveEvidence('edge-overlap-markers.png', img.encodePng(page));
    for (final m in markers) {
      expect(blue(page.getPixel(m.x, m.y + m.radius - 5)), isTrue);
      expect(white(page.getPixel(m.x, m.y + m.radius - 1)), isTrue);
      var whites = 0;
      for (var y = m.y - m.radius ~/ 2; y <= m.y + m.radius ~/ 2; y++) {
        for (var x = m.x - m.radius ~/ 2; x <= m.x + m.radius ~/ 2; x++) {
          if (white(page.getPixel(x, y))) whites++;
        }
      }
      expect(
        whites,
        greaterThan(10),
        reason:
            'number ${m.anchor.number} is visibly painted, not a blank circle',
      );
      if (m.displaced) {
        expect(blue(page.getPixel(m.anchor.x, m.anchor.y)), isTrue);
      }
    }
    expect(
      () => planReportMarkers(5, 80, [const RasterAnchor('x', 1, 2, 10)]),
      throwsFormatException,
    );
  });

  test(
    '300 densely coincident anchors retain distinct numbered callout bounds',
    () {
      final anchors = List.generate(
        300,
        (i) => RasterAnchor('point$i', i + 1, 900, 600),
      );
      final markers = planReportMarkers(1800, 1273, anchors);
      expect(markers.length, 300);
      expect(
        markers.every(
          (m) => m.displaced && m.anchor.x == 900 && m.anchor.y == 600,
        ),
        isTrue,
      );
      verifySeparation(markers, 1800, 1273);
    },
  );

  test('rotated cropped PDF anchor and detail crop track actual drawing ink; photo intact', () async {
    final previousCache = Pdfrx.cacheDirectoryPath;
    final cache = await Directory.systemTemp.createTemp(
      'report-marker-geometry-',
    );
    Pdfrx.cacheDirectoryPath = cache.path;
    addTearDown(() async {
      Pdfrx.cacheDirectoryPath = previousCache;
      await cache.delete(recursive: true);
    });
    final store = SiteStore(NativeDatabase.memory());
    addTearDown(store.close);
    final d = await store.importPdf('Rotated crop', rotatedCroppedPlan());
    const point = (
      id: 'actual-ink',
      number: 1,
      page: 1,
      x: .25,
      y: .70,
      note: 'Red source target',
    );
    await store.save(d.id, point, point.note);
    final photo = img.Image(width: 80, height: 40)
      ..clear(img.ColorRgb8(220, 20, 40));
    await store.attach(point.id, (
      id: 'evidence',
      bytes: Uint8List.fromList(img.encodeJpg(photo)),
    ));
    final report = await readInspectionReport(store, d);
    final sheet = img.decodeJpg(report.sheets.single.marked.jpeg)!;
    final finding = report.findings.single;
    saveEvidence(
      'rotated-cropped-actual-sheet.jpg',
      report.sheets.single.marked.jpeg,
    );
    saveEvidence('rotated-cropped-actual-detail.jpg', finding.crop.jpeg);
    expect(sheet.width, 900);
    expect(sheet.height, 1800);
    final x = (point.x * (sheet.width - 1)).round();
    final y = (point.y * (sheet.height - 1)).round();
    // The red source patch surrounds the true marker; a second rotation or
    // MediaBox-based mapping would move it hundreds of pixels away.
    expect(red(sheet.getPixel(x + 60, y)), isTrue);
    expect(blue(sheet.getPixel(x, y + 19)), isTrue);
    final bounds = finding.marker!;
    expect(
      (bounds.left + bounds.width / 2) * sheet.width,
      closeTo(x + .5, .51),
    );
    expect(
      (bounds.top + bounds.height / 2) * sheet.height,
      closeTo(y + .5, .51),
    );
    final crop = img.decodeJpg(finding.crop.jpeg)!;
    final left = (x - crop.width ~/ 2).clamp(0, sheet.width - crop.width);
    final top = (y - crop.height ~/ 2).clamp(0, sheet.height - crop.height);
    expect(red(crop.getPixel(x - left + 60, y - top)), isTrue);
    expect(blue(crop.getPixel(x - left, y - top + 14)), isTrue);
    expect(finding.x, point.x);
    expect(finding.y, point.y);
    expect(finding.photos.length, 1);
    expect(finding.photos.single.width, 80);
    expect(finding.photos.single.height, 40);
  });
}
