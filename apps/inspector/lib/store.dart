import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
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

/// The pilot keeps each imported PDF as a separate, local inspection.
class SiteStore extends GeneratedDatabase {
  SiteStore(super.executor);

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
  int get schemaVersion => 1;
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
        note TEXT NOT NULL, UNIQUE(drawing, number)
      )''');
      await customStatement('''CREATE TABLE photos (
        id TEXT PRIMARY KEY, pin TEXT NOT NULL REFERENCES pins(id) ON DELETE CASCADE,
        data BLOB NOT NULL
      )''');
      await customStatement('CREATE INDEX photos_pin ON photos(pin)');
    },
    beforeOpen: (_) => customStatement('PRAGMA foreign_keys = ON'),
  );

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

  Future<void> save(String drawing, Pin pin, String note) => customStatement(
    '''INSERT INTO pins(id,drawing,number,page,x,y,note) VALUES(?,?,?,?,?,?,?)
       ON CONFLICT(id) DO UPDATE SET note=excluded.note''',
    [pin.id, drawing, pin.number, pin.page, pin.x, pin.y, note],
  );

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
    await customStatement("DELETE FROM pins WHERE drawing=?", [id]);
    await customStatement("DELETE FROM drawings WHERE id=?", [id]);
  });

  Future<void> detach(String id) =>
      customStatement('DELETE FROM photos WHERE id=?', [id]);
  Future<void> remove(String pin) =>
      customStatement('DELETE FROM pins WHERE id=?', [pin]);
}
