import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inspector_assistant/report/report_photo.dart';

void main() {
  test('phone JPEG orientation keeps each corner in place and strips EXIF', () {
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
      final header = img.JpegDecoder().startDecode(blob) as img.JpegInfo;
      final result = orientedReportJpeg(blob, header, 5);
      if (o == 1) {
        expect(result, isNull);
        continue;
      }
      expect(result, isNotNull);
      expect((result!.width, result.height), o < 5 ? (480, 240) : (240, 480));
      expect(img.decodeJpgExif(result.jpeg), isNull);
      final image = img.decodeJpg(result.jpeg)!;
      final corners = [
        for (final y in [.25, .75])
          for (final x in [.25, .75])
            image
                .getPixel((image.width * x).floor(), (image.height * y).floor())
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
  });
}
