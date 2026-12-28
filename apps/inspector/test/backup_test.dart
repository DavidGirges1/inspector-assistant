import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/backup.dart';
import 'package:inspector_assistant/store.dart';

void main() {
  late SiteStore db;
  late Drawing source;
  final bytes = Uint8List.fromList([0, 5, 255]);
  const pin = (id: 'a', number: 3, page: 1, x: 0.0, y: 1.0, note: '');
  setUp(() async {
    db = SiteStore(NativeDatabase.memory());
    source = await db.importPdf('مخطط.pdf', bytes);
  });
  tearDown(() => db.close());

  test(
    'restoring an empty drawing creates a new independent inspection',
    () async {
      final backup = await createBackup(db, source);
      final copy = await restoreBackup(db, backup, countPages: (_) async => 1);
      expect(copy.name, source.name);
      expect(copy.id, isNot(source.id));
      expect(await db.pins(copy.id), isEmpty);
    },
  );

  test('round trip preserves coordinates, gaps, Unicode and ordered original photos', () async {
    await db.save(source.id, pin, 'عمود 2');
    const other = (id: 'b', number: 5, page: 2, x: .21, y: .71, note: '');
    await db.saveWithPhoto(source.id, other, '', (id: 'p1', bytes: bytes));
    await db.attach('b', (id: 'p2', bytes: Uint8List.fromList([4])));
    final backup = await createBackup(db, source);
    final copy = await restoreBackup(
      db,
      backup,
      countPages: (pdf) async {
        expect(pdf, bytes);
        return 2;
      },
    );
    final pins = await db.pins(copy.id);
    expect(pins.map((p) => p.number), [3, 5]);
    expect(pins.first.note, 'عمود 2');
    expect(
      (pins.last.page, pins.last.x, pins.last.y, pins.last.note),
      (2, .21, .71, ''),
    );
    expect(pins.last.id, isNot('b'));
    await db.deleteDrawing(source.id);
    expect(await db.photos('b'), isEmpty);
    expect(await db.drawings(), [copy]);
    expect(await db.pdf(copy.id), bytes);
    expect((await db.photos(pins.last.id)).map((p) => p.bytes), [
      bytes,
      [4],
    ]);
  });

  test('corruption and a late page error leave no partial copy', () async {
    await db.save(source.id, pin, 'Note');
    await db.save(source.id, (
      id: 'b',
      number: 6,
      page: 2,
      x: .2,
      y: .6,
      note: '',
    ), 'Second');
    final backup = await createBackup(db, source);
    await expectLater(
      restoreBackup(db, backup, countPages: (_) async => 1),
      throwsFormatException,
    );
    backup[15] ^= 1;
    await expectLater(
      restoreBackup(db, backup, countPages: (_) async => 2),
      throwsFormatException,
    );
    expect(await db.drawings(), [source]);
    expect(await db.pins(source.id), hasLength(2));
  });
}
