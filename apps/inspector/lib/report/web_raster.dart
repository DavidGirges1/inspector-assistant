// The browser's native image decoder bakes EXIF orientation. Canvas JPEG
// encoding emits pixels only, never the source EXIF, GPS or ICC payload.
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'report_data.dart';

Future<ReportRaster> _canvasJpeg(
  int width,
  int height,
  void Function(web.CanvasRenderingContext2D) draw,
) async {
  final canvas = web.HTMLCanvasElement()
    ..width = width
    ..height = height;
  try {
    final raw = canvas.getContext('2d');
    if (raw == null) throw const FormatException('Canvas unavailable.');
    final ctx = raw as web.CanvasRenderingContext2D;
    draw(ctx);
    // Chromium can defer toBlob() until an idle frame. A continuously
    // animated progress dialog can turn each tiny crop into a multi-second
    // wait. Pixels are already limited to at most 1400 px along either edge.
    const prefix = 'data:image/jpeg;base64,';
    final encoded = canvas.toDataURL('image/jpeg', 0.83.toJS);
    if (!encoded.startsWith(prefix) || encoded.length == prefix.length) {
      throw const FormatException('JPEG encoding failed.');
    }
    return ReportRaster(
      base64Decode(encoded.substring(prefix.length)),
      width,
      height,
    );
  } finally {
    // A discarded report must not keep a native pixel backing store alive.
    canvas.width = 0;
    canvas.height = 0;
    // Yield after releasing native memory, so the next tile does not monopolize the UI.
    await Future<void>.delayed(Duration.zero);
  }
}

Future<ReportRaster> webPhoto(Uint8List bytes, int pinNumber) async {
  final url = web.URL.createObjectURL(web.Blob([bytes.toJS].toJS));
  final photo = web.HTMLImageElement()..src = url;
  try {
    await photo.decode().toDart;
    final width = photo.naturalWidth, height = photo.naturalHeight;
    if (width <= 0 || height <= 0 || width * height > 60000000) {
      throw FormatException(
        'A photo on pin $pinNumber is too large to export.',
      );
    }
    final scale = math.min(1.0, 1200 / math.max(width, height));
    final w = math.max(1, (width * scale).round());
    final h = math.max(1, (height * scale).round());
    return await _canvasJpeg(w, h, (ctx) {
      ctx.fillStyle = '#fff'.toJS;
      ctx.fillRect(0, 0, w, h);
      ctx.imageSmoothingQuality = 'high';
      ctx.drawImage(photo, 0, 0, w, h);
    });
  } finally {
    photo.removeAttribute('src');
    web.URL.revokeObjectURL(url);
  }
}

Future<ReportRaster> webPixels(Uint8List rgba, int width, int height) =>
    _canvasJpeg(width, height, (ctx) {
      final pixels = Uint8ClampedList.sublistView(rgba).toJS;
      ctx.putImageData(web.ImageData(pixels, width, height.toJS), 0, 0);
    });
