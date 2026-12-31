import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/report/report_photo.dart';

void main() {
  test('the report and photo picker accept an original JPEG unchanged', () {
    final image = img.Image(width: 3, height: 2);
    image.exif.imageIfd.imageDescription = 'Synthetic inspection';
    final bytes = img.encodeJpg(image);
    final original = Uint8List.fromList(bytes);
    final header = checkWebPhotoHeader(bytes);
    expect((header.width, header.height), (3, 2));
    expect(bytes, original);
  });

  test('unsupported and corrupt inputs give an actionable format instead of a saved photo', () {
    final heicHeader = Uint8List.fromList([
      0,
      0,
      0,
      24,
      ...'ftypheic'.codeUnits,
      0,
      0,
      0,
      0,
      ...'heicmif1'.codeUnits,
    ]);
    for (final file in [heicHeader, Uint8List(0)]) {
      expect(
        () => checkWebPhotoHeader(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'next action',
            contains('Choose a JPEG'),
          ),
        ),
      );
    }
  });
}
