import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'report_data.dart';

/// Apply the same header/size checks at web capture and later at export.
/// Do not transcode or change the evidence saved in SQLite or a backup.
img.DecodeInfo checkWebPhotoHeader(Uint8List bytes, {int? pinNumber}) {
  final subject = pinNumber == null
      ? 'This photo'
      : 'The photo on pin $pinNumber';
  img.DecodeInfo? header;
  try {
    header = img.findDecoderForData(bytes)?.startDecode(bytes);
  } catch (_) {
    // Some incomplete files fail during header parsing instead of returning null.
  }
  if (header == null) {
    throw FormatException(
      '$subject could not be read. Choose a JPEG, PNG or WebP copy. '
      'For new iPhone photos, choose Camera → Formats → Most Compatible.',
    );
  }
  if (header.width <= 0 ||
      header.height <= 0 ||
      header.width * header.height > 60000000) {
    throw FormatException(
      '$subject is too large to export. Choose a smaller copy.',
    );
  }
  return header;
}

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
