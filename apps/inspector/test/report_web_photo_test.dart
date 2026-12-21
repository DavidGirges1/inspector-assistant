import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/report/web_raster_stub.dart'
    if (dart.library.js_interop) 'package:inspector_assistant/report/web_raster.dart';

void main() {
  test(
    'phone JPEG orientation keeps each corner in place and strips EXIF',
    () async {
      // A non-square picture with four different corners catches both mirroring
      // and wrong row stride. The expected orders are TL, TR, BL, BR.
      final original = img.Image(width: 480, height: 240);
      for (final p in original) {
        final value = <int>[
          22,
          78,
          157,
          231,
        ][(p.y >= 120 ? 2 : 0) + (p.x >= 240 ? 1 : 0)];
        p.setRgb(value, value, value);
      }
      const expected = <List<int>>[
        [22, 78, 157, 231],
        [78, 22, 231, 157],
        [231, 157, 78, 22],
        [157, 231, 22, 78],
        [22, 157, 78, 231],
        [157, 22, 231, 78],
        [231, 78, 157, 22],
        [78, 231, 22, 157],
      ];
      for (var o = 1; o <= 8; o++) {
        original.exif.imageIfd.orientation = o;
        original.exif.imageIfd.imageDescription = 'Private QA EXIF';
        final blob = img.encodeJpg(original, quality: 90);
        final result = await webPhoto(blob, 5);
        expect((result.width, result.height), o < 5 ? (480, 240) : (240, 480));
        expect(img.decodeJpgExif(result.jpeg), isNull);
        final image = img.decodeJpg(result.jpeg)!;
        final corners = [
          for (final y in [.25, .75])
            for (final x in [.25, .75])
              image
                  .getPixel(
                    (image.width * x).floor(),
                    (image.height * y).floor(),
                  )
                  .r
                  .toInt(),
        ];
        for (var i = 0; i < 4; i++) {
          expect(
            corners[i],
            closeTo(expected[o - 1][i], 4),
            reason: 'orientation $o corner $i',
          );
        }
      }
    },
    skip: !kIsWeb,
  );
  test(
    'plan raster reads the actual RGBA subview, not the buffer prefix',
    () async {
      final data = Uint8List(4 * 16 * 16 + 32);
      final pixels = Uint8List.sublistView(data, 32);
      for (var i = 0; i < pixels.length; i += 4) {
        pixels[i] = 230;
        pixels[i + 1] = 20;
        pixels[i + 2] = 45;
        pixels[i + 3] = 255;
      }
      final out = await webPixels(pixels, 16, 16);
      final cell = img.decodeJpg(out.jpeg)!.getPixel(0, 0);
      expect(cell.r, closeTo(230, 5));
      expect(cell.g, closeTo(20, 5));
      expect(cell.b, closeTo(45, 5));
    },
    skip: !kIsWeb,
  );
}
