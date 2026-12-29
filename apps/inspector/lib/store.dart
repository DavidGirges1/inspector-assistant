import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:uuid/uuid.dart';

typedef Drawing = ({String id, String name});
typedef DrawingEntry = ({Drawing drawing, int count});
typedef Pin = ({
  String id,
  int number,
  int page,
  double x,
  double y,
  String note,
});
typedef Photo = ({String id, Uint8List bytes});
typedef EditorDraft = ({
  String id,
  String drawing,
  String pinId,
  int number,
  int page,
  double x,
  double y,
  String note,
  bool awaitingCamera,
  int updatedAt,
});

/// Thrown when a concurrent edit (for example in another browser tab) has
/// already modified the same pin revision since this editor loaded it.
class ConcurrentEditException implements Exception {
  const ConcurrentEditException(this.pinId);
  final String pinId;

  @override
  String toString() =>
      'This observation was updated in another tab. Reload before saving.';
}

/// The pilot keeps each imported PDF as a separate, local inspection.
class SiteStore extends GeneratedDatabase {
  SiteStore(super.executor, {this.onBeforeUpgradeV2});

  /// Optional test hook invoked inside the v1 -> v2 upgrade transaction so
  /// rollback behavior can be verified without altering production code paths.
  final Future<void> Function(SiteStore store)? onBeforeUpgradeV2;

  factory SiteStore.local() => SiteStore(
    driftDatabase(
      name: 'inspector_assistant',
      web: DriftWebOptions(
        sqlite3Wasm: Uri.parse('sqlite3.wasm'),
        driftWorker: Uri.parse('drift_worker.js'),
        onResult: (result) {
          if (result.chosenImplementation ==
              WasmStorageImplementation.inMemory) {
            throw StateError('This browser cannot persist inspections.');
          }
        },
      ),
    ),
  );

  @override
  int get schemaVersion => 2;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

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
        note TEXT NOT NULL,
        rev INTEGER NOT NULL DEFAULT 1,
        UNIQUE(drawing, number)
      )''');
      await customStatement('''CREATE TABLE photos (
        id TEXT PRIMARY KEY, pin TEXT NOT NULL REFERENCES pins(id) ON DELETE CASCADE,
        data BLOB NOT NULL
      )''');
      await customStatement('CREATE INDEX photos_pin ON photos(pin)');
      await _createV2Tables();
    },
    onUpgrade: (_, from, to) async {
      // Transactional, additive-only migration. Never drop or recreate tables.
      await transaction(() async {
        if (from < 2) {
          final hook = onBeforeUpgradeV2;
          if (hook != null) await hook(this);
          final cols = await customSelect('PRAGMA table_info(pins)').get();
          final hasRev = cols.any((r) => r.read<String>('name') == 'rev');
          if (!hasRev) {
            await customStatement(
              'ALTER TABLE pins ADD COLUMN rev INTEGER NOT NULL DEFAULT 1',
            );
          }
          await _createV2Tables();
        }
      });
    },
    beforeOpen: (_) async {
      await customStatement('PRAGMA foreign_keys = ON');
      if (!kIsWeb) {
        try {
          await customStatement('PRAGMA journal_mode = WAL');
        } catch (_) {
          // In-memory or restricted VFS databases ignore WAL safely.
        }
      }
    },
  );

  Future<void> _createV2Tables() async {
    await customStatement('''CREATE TABLE IF NOT EXISTS editor_drafts (
      id TEXT PRIMARY KEY,
      drawing TEXT NOT NULL REFERENCES drawings(id) ON DELETE CASCADE,
      pin_id TEXT NOT NULL,
      number INTEGER NOT NULL,
      page INTEGER NOT NULL CHECK(page > 0),
      x REAL NOT NULL CHECK(x BETWEEN 0 AND 1),
      y REAL NOT NULL CHECK(y BETWEEN 0 AND 1),
      note TEXT NOT NULL,
      awaiting_camera INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL
    )''');
    await customStatement('''CREATE TABLE IF NOT EXISTS app_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )''');
  }

  Future<Drawing> importPdf(String name, Uint8List data) async {
    final id = const Uuid().v4();
    await customStatement('INSERT INTO drawings VALUES (?, ?, ?)', [
      id,
      name,
      data,
    ]);
    return (id: id, name: name);
  }

  static const sampleId = 'training-sheet-v1';
  static const sampleName = 'Training drawing.pdf';

  Future<Drawing> openSample(Uint8List bytes) async {
    await customStatement(
      'INSERT INTO drawings(id,name,data) VALUES(?,?,?) ON CONFLICT(id) DO NOTHING',
      [sampleId, sampleName, bytes],
    );
    return (id: sampleId, name: sampleName);
  }

  // Old versions could leave a pin without a note or photo after interruption.
  // Hide these rows without deleting them or reusing their stored numbers.
  static const _hasEvidence =
      "(length(trim(p.note, char(32,9,10,13))) > 0 OR EXISTS (SELECT 1 FROM photos f WHERE f.pin=p.id))";

  Future<int> nextPinNumber(String drawing) async => (await customSelect(
    'SELECT COALESCE(MAX(number), 0) + 1 AS next FROM pins WHERE drawing = ?',
    variables: [Variable(drawing)],
  ).getSingle()).read<int>('next');

  Future<List<DrawingEntry>> libraryEntries() async => [
    for (final row in await customSelect(
      '''SELECT d.id, d.name, COUNT(p.id) AS pin_count FROM drawings d
         LEFT JOIN pins p ON p.drawing = d.id AND $_hasEvidence
         GROUP BY d.id, d.name ORDER BY d.rowid DESC''',
    ).get())
      (
        drawing: (id: row.read<String>('id'), name: row.read<String>('name')),
        count: row.read<int>('pin_count'),
      ),
  ];

  Future<List<Drawing>> drawings() async => [
    for (final r in await customSelect(
      'SELECT id,name FROM drawings ORDER BY rowid DESC',
    ).get())
      (id: r.read<String>('id'), name: r.read<String>('name')),
  ];

  Future<Uint8List> pdf(String id) async => (await customSelect(
    'SELECT data FROM drawings WHERE id = ?',
    variables: [Variable(id)],
  ).getSingle()).read<Uint8List>('data');

  Future<List<Pin>> pins(String drawing) async => [
    for (final r in await customSelect(
      'SELECT p.* FROM pins p WHERE p.drawing = ? AND $_hasEvidence ORDER BY p.number',
      variables: [Variable(drawing)],
    ).get())
      (
        id: r.read<String>('id'),
        number: r.read<int>('number'),
        page: r.read<int>('page'),
        x: r.read<double>('x'),
        y: r.read<double>('y'),
        note: r.read<String>('note'),
      ),
  ];

  Future<int?> pinRevision(String pinId) async {
    final row = await customSelect(
      'SELECT rev FROM pins WHERE id = ?',
      variables: [Variable(pinId)],
    ).getSingleOrNull();
    return row?.read<int>('rev');
  }

  Future<void> save(
    String drawing,
    Pin pin,
    String note, {
    int? expectedRev,
  }) async {
    if (expectedRev != null) {
      final updated = await customUpdate(
        'UPDATE pins SET note = ?, rev = rev + 1 WHERE id = ? AND rev = ?',
        variables: [Variable(note), Variable(pin.id), Variable(expectedRev)],
      );
      if (updated == 0) {
        final exists = await pinRevision(pin.id);
        if (exists != null) throw ConcurrentEditException(pin.id);
        await customStatement(
          '''INSERT INTO pins(id,drawing,number,page,x,y,note,rev) VALUES(?,?,?,?,?,?,?,1)
             ON CONFLICT(id) DO UPDATE SET note=excluded.note, rev=pins.rev+1''',
          [pin.id, drawing, pin.number, pin.page, pin.x, pin.y, note],
        );
      }
      return;
    }
    await customStatement(
      '''INSERT INTO pins(id,drawing,number,page,x,y,note,rev) VALUES(?,?,?,?,?,?,?,1)
         ON CONFLICT(id) DO UPDATE SET note=excluded.note, rev=pins.rev+1''',
      [pin.id, drawing, pin.number, pin.page, pin.x, pin.y, note],
    );
  }

  Future<List<Photo>> photos(String pin) async => [
    for (final r in await customSelect(
      'SELECT * FROM photos WHERE pin = ? ORDER BY rowid',
      variables: [Variable(pin)],
    ).get())
      (id: r.read<String>('id'), bytes: r.read<Uint8List>('data')),
  ];

  Future<void> attach(String pin, Photo photo) => customStatement(
    'INSERT INTO photos VALUES(?,?,?)',
    [photo.id, pin, photo.bytes],
  );

  Future<void> saveWithPhoto(
    String drawing,
    Pin pin,
    String note,
    Photo photo,
  ) => transaction(() async {
    await save(drawing, pin, note);
    await attach(pin.id, photo);
  });

  Future<void> saveAndDetach(
    String drawing,
    Pin pin,
    String note,
    String photoId,
  ) => transaction(() async {
    final removed = await customUpdate(
      'DELETE FROM photos WHERE id = ? AND pin = ?',
      variables: [Variable(photoId), Variable(pin.id)],
    );
    if (removed != 1) throw StateError('This attachment has changed.');
    await save(drawing, pin, note);
  });

  Future<void> deleteDrawing(String id) => transaction(() async {
    await customStatement('DELETE FROM editor_drafts WHERE drawing=?', [id]);
    await customStatement('DELETE FROM pins WHERE drawing=?', [id]);
    await customStatement('DELETE FROM drawings WHERE id=?', [id]);
  });

  Future<void> detach(String id) =>
      customStatement('DELETE FROM photos WHERE id=?', [id]);
  Future<void> remove(String pin) => transaction(() async {
    await customStatement('DELETE FROM editor_drafts WHERE pin_id=?', [pin]);
    await customStatement('DELETE FROM pins WHERE id=?', [pin]);
  });

  // Recoverable unsaved editor drafts (text + pending camera capture state).
  Future<void> saveEditorDraft({
    required String drawing,
    required Pin pin,
    required String note,
    bool awaitingCamera = false,
  }) => customStatement(
    '''INSERT INTO editor_drafts(id,drawing,pin_id,number,page,x,y,note,awaiting_camera,updated_at)
       VALUES(?,?,?,?,?,?,?,?,?,?)
       ON CONFLICT(id) DO UPDATE SET
         note=excluded.note,
         awaiting_camera=excluded.awaiting_camera,
         updated_at=excluded.updated_at''',
    [
      pin.id,
      drawing,
      pin.id,
      pin.number,
      pin.page,
      pin.x,
      pin.y,
      note,
      awaitingCamera ? 1 : 0,
      DateTime.now().toUtc().millisecondsSinceEpoch,
    ],
  );

  Future<void> clearEditorDraft(String pinId) =>
      customStatement('DELETE FROM editor_drafts WHERE id = ?', [pinId]);

  Future<EditorDraft?> latestEditorDraft({
    bool awaitingCameraOnly = false,
  }) async {
    final sql = awaitingCameraOnly
        ? 'SELECT * FROM editor_drafts WHERE awaiting_camera = 1 ORDER BY updated_at DESC LIMIT 1'
        : 'SELECT * FROM editor_drafts ORDER BY updated_at DESC LIMIT 1';
    final r = await customSelect(sql).getSingleOrNull();
    if (r == null) return null;
    return (
      id: r.read<String>('id'),
      drawing: r.read<String>('drawing'),
      pinId: r.read<String>('pin_id'),
      number: r.read<int>('number'),
      page: r.read<int>('page'),
      x: r.read<double>('x'),
      y: r.read<double>('y'),
      note: r.read<String>('note'),
      awaitingCamera: r.read<int>('awaiting_camera') == 1,
      updatedAt: r.read<int>('updated_at'),
    );
  }

  Future<String?> getMeta(String key) async {
    final row = await customSelect(
      'SELECT value FROM app_meta WHERE key = ?',
      variables: [Variable(key)],
    ).getSingleOrNull();
    return row?.read<String>('value');
  }

  Future<void> setMeta(String key, String value) => customStatement(
    '''INSERT INTO app_meta(key, value) VALUES(?, ?)
       ON CONFLICT(key) DO UPDATE SET value = excluded.value''',
    [key, value],
  );
}
