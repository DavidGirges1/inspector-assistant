import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show MigrationStrategy;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/store.dart';

void main() {
  test('v1 to v2 migration preserves drawings, pins, notes, coordinates, photos and order', () async {
    final dir = Directory.systemTemp.createTempSync();
    final dbFile = File('${dir.path}/v1.db');
    addTearDown(() => dir.deleteSync(recursive: true));

    final pdfBytes = Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2d]);
    final p1 = Uint8List.fromList([1, 2, 3, 4]);
    final p2 = Uint8List.fromList([5, 6, 7, 8]);

    // Seed a genuine v1 schema database.
    final v1 = _V1SeedStore(NativeDatabase(dbFile));
    await v1.customStatement('INSERT INTO drawings VALUES (?, ?, ?)', [
      'd-1',
      'Plan A.pdf',
      pdfBytes,
    ]);
    await v1.customStatement('INSERT INTO pins VALUES (?, ?, ?, ?, ?, ?, ?)', [
      'pin-1',
      'd-1',
      1,
      2,
      0.25,
      0.75,
      'Corner crack — Arabic: شرخ',
    ]);
    await v1.customStatement('INSERT INTO photos VALUES (?, ?, ?)', [
      'ph-1',
      'pin-1',
      p1,
    ]);
    await v1.customStatement('INSERT INTO photos VALUES (?, ?, ?)', [
      'ph-2',
      'pin-1',
      p2,
    ]);
    await v1.close();

    // Open with v2 SiteStore (triggers transactional upgrade).
    final v2 = SiteStore(NativeDatabase(dbFile));
    addTearDown(v2.close);
    final drawings = await v2.drawings();
    expect(drawings, [(id: 'd-1', name: 'Plan A.pdf')]);
    expect(await v2.pdf('d-1'), pdfBytes);
    final pins = await v2.pins('d-1');
    expect(pins, [
      (
        id: 'pin-1',
        number: 1,
        page: 2,
        x: 0.25,
        y: 0.75,
        note: 'Corner crack — Arabic: شرخ',
      ),
    ]);
    expect(await v2.pinRevision('pin-1'), 1);
    final photos = await v2.photos('pin-1');
    expect(photos.map((p) => p.id), ['ph-1', 'ph-2']);
    expect(photos[0].bytes, p1);
    expect(photos[1].bytes, p2);

    // v2 tables are usable immediately after migration.
    await v2.saveEditorDraft(
      drawing: 'd-1',
      pin: pins.single,
      note: 'In-progress draft',
      awaitingCamera: true,
    );
    final draft = await v2.latestEditorDraft(awaitingCameraOnly: true);
    expect(draft?.note, 'In-progress draft');
    expect(draft?.awaitingCamera, isTrue);
    await v2.setMeta('last_version', '1.0.0+2');
    expect(await v2.getMeta('last_version'), '1.0.0+2');
  });

  test(
    'failed v1 to v2 migration rolls back transactionally with zero data loss',
    () async {
      final dir = Directory.systemTemp.createTempSync();
      final dbFile = File('${dir.path}/v1_fail.db');
      addTearDown(() => dir.deleteSync(recursive: true));

      final v1 = _V1SeedStore(NativeDatabase(dbFile));
      await v1.customStatement('INSERT INTO drawings VALUES (?, ?, ?)', [
        'd-1',
        'Safe.pdf',
        Uint8List.fromList([9, 8, 7]),
      ]);
      await v1.customStatement(
        'INSERT INTO pins VALUES (?, ?, ?, ?, ?, ?, ?)',
        ['pin-1', 'd-1', 1, 1, 0.5, 0.5, 'Must survive'],
      );
      await v1.close();

      final failing = SiteStore(
        NativeDatabase(dbFile),
        onBeforeUpgradeV2: (_) async {
          throw StateError('Simulated upgrade failure');
        },
      );
      await expectLater(failing.drawings(), throwsStateError);
      await failing.close();

      // Reopen cleanly; all original v1 data must remain intact.
      final recovered = SiteStore(NativeDatabase(dbFile));
      addTearDown(recovered.close);
      expect((await recovered.pins('d-1')).single.note, 'Must survive');
      expect(await recovered.pdf('d-1'), Uint8List.fromList([9, 8, 7]));
    },
  );

  test('concurrent edit detection rejects stale revision overwrite', () async {
    final db = SiteStore(NativeDatabase.memory());
    addTearDown(db.close);
    final drawing = await db.importPdf('sheet.pdf', Uint8List.fromList([1]));
    const pin = (id: 'p1', number: 1, page: 1, x: 0.3, y: 0.4, note: 'Initial');
    await db.save(drawing.id, pin, 'Initial');
    final rev1 = await db.pinRevision('p1');
    expect(rev1, 1);

    // Tab B saves a newer edit.
    await db.save(drawing.id, pin, 'From tab B', expectedRev: rev1);
    expect(await db.pinRevision('p1'), 2);

    // Tab A tries to overwrite using stale rev1.
    await expectLater(
      db.save(drawing.id, pin, 'Stale from tab A', expectedRev: rev1),
      throwsA(isA<ConcurrentEditException>()),
    );
    expect((await db.pins(drawing.id)).single.note, 'From tab B');
  });
}

class _V1SeedStore extends SiteStore {
  _V1SeedStore(super.executor);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement('''CREATE TABLE drawings (
        id TEXT PRIMARY KEY, name TEXT NOT NULL, data BLOB NOT NULL
      )''');
      await customStatement('''CREATE TABLE pins (
        id TEXT PRIMARY KEY, drawing TEXT NOT NULL REFERENCES drawings(id),
        number INTEGER NOT NULL, page INTEGER NOT NULL CHECK(page > 0),
        x REAL NOT NULL CHECK(x BETWEEN 0 AND 1),
        y REAL NOT NULL CHECK(y BETWEEN 0 AND 1),
        note TEXT NOT NULL, UNIQUE(drawing, number)
      )''');
      await customStatement('''CREATE TABLE photos (
        id TEXT PRIMARY KEY, pin TEXT NOT NULL REFERENCES pins(id) ON DELETE CASCADE,
        data BLOB NOT NULL
      )''');
      await customStatement('CREATE INDEX photos_pin ON photos(pin)');
    },
  );
}
