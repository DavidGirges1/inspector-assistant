import 'dart:typed_data';

import 'report_data.dart';

Future<ReportRaster> webPhoto(Uint8List bytes, int pinNumber) =>
    throw UnsupportedError('Browser only');
Future<ReportRaster> webPixels(Uint8List rgba, int width, int height) =>
    throw UnsupportedError('Browser only');
