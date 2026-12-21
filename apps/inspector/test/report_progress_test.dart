import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/report/report_snapshot.dart';
import 'package:inspector_assistant/store.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'progress counts each actual plan, finding crop and photo exactly once',
    () async {
      final previousCache = Pdfrx.cacheDirectoryPath;
      final cache = await Directory.systemTemp.createTemp('report-progress-');
      Pdfrx.cacheDirectoryPath = cache.path;
      addTearDown(() async {
        Pdfrx.cacheDirectoryPath = previousCache;
        await cache.delete(recursive: true);
      });
      final store = SiteStore(NativeDatabase.memory());
      addTearDown(store.close);
      final plan = await rootBundle.load('assets/training-sheet.pdf');
      final drawing = await store.importPdf(
        'Training',
        Uint8List.sublistView(plan),
      );
      for (final n in [1, 2]) {
        final pin = (
          id: 'p$n',
          number: n,
          page: n,
          x: 0.4,
          y: 0.6,
          note: 'Note $n',
        );
        await store.save(drawing.id, pin, pin.note);
      }
      await store.attach('p1', (
        id: 'photo',
        bytes: img.encodePng(img.Image(width: 20, height: 10)),
      ));
      final actual = <(int, int)>[];
      final result = await readInspectionReport(
        store,
        drawing,
        onRasterProgress: (done, total) => actual.add((done, total)),
      );
      expect(actual, [for (int n = 1; n <= 5; n++) (n, 5)]);
      expect(result.findings.map((item) => item.photos.length), [1, 0]);
    },
  );
}
