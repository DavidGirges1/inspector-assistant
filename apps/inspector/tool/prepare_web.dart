import 'dart:io';

import 'package:crypto/crypto.dart';

Future<void> main() async {
  const digest =
      'e7451780e78c56ff864fe9317a0fbcd6aeb2e8de3beba7f5efd963202f7ec3d9';
  final file = File('web/sqlite3.wasm');
  if (!file.existsSync() ||
      sha256.convert(file.readAsBytesSync()).toString() != digest) {
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse(
          'https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-3.9.3/sqlite3.wasm',
        ),
      );
      final response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException('SQLite download failed');
      }
      final bytes = await response.fold<List<int>>(
        [],
        (b, chunk) => b..addAll(chunk),
      );
      if (sha256.convert(bytes).toString() != digest) {
        throw StateError('SQLite checksum mismatch');
      }
      await file.writeAsBytes(bytes);
    } finally {
      client.close();
    }
  }
  final worker = await Process.start(Platform.resolvedExecutable, [
    'compile',
    'js',
    '-O2',
    'tool/worker.dart',
    '-o',
    'web/drift_worker.js',
  ], mode: ProcessStartMode.inheritStdio);
  exitCode = await worker.exitCode;
}
