import 'dart:typed_data';

/// A single input larger than this already cannot be backed up or reported.
/// The aggregate inspection budget is still enforced by those operations.
const maxPortableSourceBytes = 128 * 1024 * 1024;

class FieldFileTooLarge extends FormatException {
  FieldFileTooLarge(String kind)
    : super(
        '$kind exceeds the 128 MiB limit for reports and backups. '
        'Choose a smaller copy. The original file is unchanged.',
      );
}

/// Browser Files supplies the length without loading the entire file into RAM.
Future<Uint8List> readWebFieldFile({
  required String kind,
  required Future<int> Function() length,
  required Future<Uint8List> Function() read,
}) async {
  if (await length() > maxPortableSourceBytes) throw FieldFileTooLarge(kind);
  return read();
}
