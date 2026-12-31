import 'dart:typed_data';

Future<bool?> browserPersistence(bool request) async => null;

void requestBrowserDownload(String name, String mime, Uint8List bytes) =>
    throw UnsupportedError('Browser download is not available on this device.');
