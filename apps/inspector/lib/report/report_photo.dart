import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'report_data.dart';

/// Web video-frame readback can use a different stride from its EXIF-oriented
/// dimensions. Decode these JPEGs to oriented RGB pixels before exporting.
ReportRaster? orientedReportJpeg(
  Uint8List bytes,
  img.JpegInfo header,
  int pinNumber,
) {
  final orientation = img.decodeJpgExif(bytes)?.imageIfd.orientation ?? 1;
  if (orientation < 2 || orientation > 8) return null;

  const maxEdge = 1200;
  final longEdge = math.max(header.width, header.height);
  var divisor = 1;
  while (divisor < 8 && longEdge >= maxEdge * divisor * 2) {
    divisor *= 2;
  }
  final decoded = img.JpegDecoder(
    scale: divisor,
    maxPixels: 60 * 1000 * 1000,
  ).decode(bytes);
  if (decoded == null) {
    throw FormatException(
      'The photo on pin $pinNumber could not be decoded. No report was saved.',
    );
  }
  final swapsAxes = orientation >= 5;
  final factor = math.min(1.0, maxEdge / longEdge);
  final width = math.max(
    1,
    ((swapsAxes ? header.height : header.width) * factor).round(),
  );
  final height = math.max(
    1,
    ((swapsAxes ? header.width : header.height) * factor).round(),
  );
  final sized = width == decoded.width && height == decoded.height
      ? decoded
      : img.copyResize(
          decoded,
          width: width,
          height: height,
          interpolation: img.Interpolation.average,
        );
  // The decoder retains EXIF/ICC. Only pixels belong in a shared draft.
  final rgb = sized.getBytes(order: img.ChannelOrder.rgb);
  final clean = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgb.buffer,
    bytesOffset: rgb.offsetInBytes,
    order: img.ChannelOrder.rgb,
  );
  return ReportRaster(img.encodeJpg(clean, quality: 83), width, height);
}
