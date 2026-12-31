import 'dart:js_interop';
import 'dart:typed_data';

@JS('inspectorLocalFiles')
external _LocalFiles? get _localFiles;

extension type _LocalFiles(JSObject _) implements JSObject {
  external JSPromise<JSBoolean?> persistence(bool request);
  external void download(String name, String mime, JSUint8Array bytes);
}

Future<bool?> browserPersistence(bool request) async {
  try {
    final result = await _localFiles?.persistence(request).toDart;
    return result?.toDart;
  } catch (_) {
    return null;
  }
}

void requestBrowserDownload(String name, String mime, Uint8List bytes) {
  final bridge = _localFiles;
  if (bridge == null) throw StateError('The browser download is unavailable.');
  bridge.download(name, mime, bytes.toJS);
}
