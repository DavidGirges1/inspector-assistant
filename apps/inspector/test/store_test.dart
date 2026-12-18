import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/store.dart';

void main() {
  const point = (id: 'n1', number: 1, page: 2, x: 0.25, y: 0.875, note: '');
  final bytes = Uint8List.fromList([1, 2, 3]);

  test(
    'a note and its photos survive a restart and stay on the original page',
    () async {
      final folder = Directory.systemTemp.createTempSync();
      final file = File('${folder.path}/draft.db');
      final db = SiteStore(NativeDatabase(file));
      final drawing = await db.importPdf('مسقط.pdf', bytes);
      await db.save(drawing.id, point, 'Draft');
      await db.attach(point.id, (id: 'a', bytes: bytes));
      await db.attach(point.id, (id: 'b', bytes: bytes));
      await db.save(drawing.id, point, 'Crack near joint');
      await db.close();
      final reopened = SiteStore(NativeDatabase(file));
      addTearDown(() async {
        await reopened.close();
        folder.deleteSync(recursive: true);
      });
      expect((await reopened.drawings()).single, drawing);
      expect(await reopened.pdf(drawing.id), bytes);
      final p = (await reopened.pins(drawing.id)).single;
      expect((p.page, p.x, p.y, p.note), (2, 0.25, 0.875, 'Crack near joint'));
      expect((await reopened.photos(p.id)).map((f) => f.id), ['a', 'b']);
      await reopened.detach('a');
      expect((await reopened.photos(p.id)).single.id, 'b');
      await reopened.remove(p.id);
      expect(await reopened.photos(p.id), isEmpty);
    },
  );

  test('identical file names can hold separate inspections', () async {
    final db = SiteStore(NativeDatabase.memory());
    addTearDown(db.close);
    final a = await db.importPdf('plan.pdf', bytes);
    final b = await db.importPdf('plan.pdf', bytes);
    await db.save(a.id, point, 'Note');
    expect(await db.pins(b.id), isEmpty);
    expect(a.id, isNot(b.id));
  });

  test('rejects a pin outside the drawing and a photo without a pin', () async {
    final db = SiteStore(NativeDatabase.memory());
    addTearDown(db.close);
    final a = await db.importPdf('plan.pdf', bytes);
    await expectLater(
      db.save(a.id, (
        id: 'bad',
        number: 1,
        page: 1,
        x: 1.1,
        y: 0.0,
        note: '',
      ), 'Bad'),
      throwsA(anything),
    );
    await expectLater(
      db.attach('missing', (id: 'a', bytes: bytes)),
      throwsA(anything),
    );
    expect(await db.pins(a.id), isEmpty);
  });
}
