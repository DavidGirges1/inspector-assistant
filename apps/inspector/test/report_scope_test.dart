import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/store.dart';
import 'package:inspector_assistant/report/report_snapshot.dart';

void main() {
  test('selected local drawing excludes other drawing, photos and notes, even with identical pin numbers', () async {
    final db = SiteStore(NativeDatabase.memory());
    addTearDown(db.close);
    final one = await db.importPdf('selected', Uint8List.fromList([1]));
    final two = await db.importPdf('other', Uint8List.fromList([2]));
    Pin point(String id) =>
        (id: id, number: 1, page: 1, x: .33, y: .77, note: '');
    await db.save(one.id, point('first'), 'Own note');
    await db.save(two.id, point('private'), 'Another drawing');
    await db.attach('first', (id: 'own', bytes: Uint8List.fromList([4])));
    await db.attach('private', (
      id: 'elsewhere',
      bytes: Uint8List.fromList([5]),
    ));
    final e = await loadLocalEvidence(db, one);
    expect(e.bytes, [1]);
    expect(e.pins.single.note, 'Own note');
    expect(e.photos.keys, ['first']);
    expect(e.photos['first']!.single.id, 'own');
  });
  test('missing / empty / unfinished drawing cannot export; photo-only pin retained', () async {
    final db = SiteStore(NativeDatabase.memory());
    addTearDown(db.close);
    await expectLater(
      loadLocalEvidence(db, (id: 'absent', name: 'none')),
      throwsFormatException,
    );
    final d = await db.importPdf('plan', Uint8List.fromList([1]));
    await expectLater(loadLocalEvidence(db, d), throwsFormatException);
    const p = (id: 'p', number: 1, page: 1, x: 0.0, y: 1.0, note: '');
    await db.save(d.id, p, '');
    await expectLater(loadLocalEvidence(db, d), throwsFormatException);
    await db.attach('p', (id: 'evidence', bytes: Uint8List.fromList([9])));
    expect((await loadLocalEvidence(db, d)).photos['p']!.single.bytes, [9]);
  });
}
