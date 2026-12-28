import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:uuid/uuid.dart';

import 'store.dart';

// A versioned manifest followed by the unchanged PDF, ordered photo bytes
// and a SHA-256 checksum. No decompression or archive paths during restore.
const maxBackupSize = 136 * 1024 * 1024;
const _maxManifest = 8 * 1024 * 1024;
const _invalid = FormatException(
  'This backup is damaged or unsupported. Choose an original .iab file.',
);
const _large = FormatException(
  'This draft exceeds the backup limit. Keep the local copy on this device.',
);

Future<Uint8List> createBackup(SiteStore store, Drawing drawing) async {
  final files = <Uint8List>[];
  final entries = <Map<String, Object>>[];
  await store.transaction(() async {
    final row = await store
        .customSelect(
          '''
      SELECT length(d.data) + COALESCE(SUM(length(f.data)),0) AS size
      FROM drawings d LEFT JOIN pins p ON p.drawing=d.id
      LEFT JOIN photos f ON f.pin=p.id WHERE d.id=? GROUP BY d.id
    ''',
          variables: [Variable(drawing.id)],
        )
        .getSingle();
    if (row.read<int>('size') > maxBackupSize - _maxManifest) throw _large;
    files.add(await store.pdf(drawing.id));
    for (final p in await store.pins(drawing.id)) {
      final photos = await store.photos(p.id);
      files.addAll(photos.map((photo) => photo.bytes));
      entries.add({
        'number': p.number,
        'page': p.page,
        'x': p.x,
        'y': p.y,
        'note': p.note,
        'photos': [for (final photo in photos) photo.bytes.length],
      });
    }
  });
  final manifest = utf8.encode(
    jsonEncode({
      'format': 'inspector-1',
      'name': drawing.name,
      'pdf': files.first.length,
      'pins': entries,
    }),
  );
  if (manifest.length + 36 > _maxManifest) throw _large;
  final data = Uint8List(
    36 + manifest.length + files.fold<int>(0, (n, f) => n + f.length),
  );
  ByteData.sublistView(data).setUint32(0, manifest.length);
  var offset = 4;
  for (final file in [manifest, ...files]) {
    data.setAll(offset, file);
    offset += file.length;
  }
  data.setAll(
    offset,
    sha256.convert(Uint8List.sublistView(data, 0, offset)).bytes,
  );
  return data;
}

Future<Drawing> restoreBackup(
  SiteStore store,
  Uint8List data, {
  required Future<int> Function(Uint8List) countPages,
}) async {
  if (data.length < 36 || data.length > maxBackupSize) throw _invalid;
  final end = data.length - 32;
  final digest = sha256.convert(Uint8List.sublistView(data, 0, end));
  if (digest != Digest(Uint8List.sublistView(data, end))) throw _invalid;
  var offset = 4;
  Uint8List read(Object? length) {
    if (length is! int || length <= 0 || length > end - offset) throw _invalid;
    offset += length;
    // Do not clone the full backup buffer for each SQLite worker message.
    return data.sublist(offset - length, offset);
  }

  final size = ByteData.sublistView(data).getUint32(0);
  if (size > _maxManifest) throw _invalid;
  final dynamic manifest;
  try {
    manifest = jsonDecode(utf8.decode(read(size)));
  } on FormatException {
    throw _invalid;
  }
  if (manifest is! Map || manifest['format'] != 'inspector-1') throw _invalid;
  final name = manifest['name'], entries = manifest['pins'];
  if (name is! String || name.trim().isEmpty || entries is! List) {
    throw _invalid;
  }
  final pdf = read(manifest['pdf']);
  final pages = await countPages(pdf);
  if (pages < 1) throw _invalid;
  const uuid = Uuid();
  return store.transaction(() async {
    final drawing = await store.importPdf(name, pdf);
    final numbers = <int>{};
    for (final entry in entries) {
      if (entry is! Map) throw _invalid;
      final number = entry['number'],
          page = entry['page'],
          x = entry['x'],
          y = entry['y'],
          note = entry['note'],
          photos = entry['photos'];
      if (number is! int ||
          number < 1 ||
          !numbers.add(number) ||
          page is! int ||
          page < 1 ||
          page > pages ||
          x is! num ||
          !(x >= 0 && x <= 1) ||
          y is! num ||
          !(y >= 0 && y <= 1) ||
          note is! String ||
          photos is! List ||
          (note.trim().isEmpty && photos.isEmpty)) {
        throw _invalid;
      }
      final pin = (
        id: uuid.v4(),
        number: number,
        page: page,
        x: x.toDouble(),
        y: y.toDouble(),
        note: note,
      );
      await store.save(drawing.id, pin, note);
      for (final length in photos) {
        await store.attach(pin.id, (id: uuid.v4(), bytes: read(length)));
      }
    }
    if (offset != end) throw _invalid;
    return drawing;
  });
}
