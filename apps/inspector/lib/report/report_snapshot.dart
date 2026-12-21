import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import '../store.dart';
import 'report_data.dart';
import 'report_photo.dart';
import 'web_raster_stub.dart' if (dart.library.js_interop) 'web_raster.dart';

const _sourceLimit = 128 * 1024 * 1024;
const _outputImageLimit = 64 * 1024 * 1024;

Future<ReportRaster> _jpeg(img.Image image) async {
  if (kIsWeb) {
    return webPixels(
      image.getBytes(order: img.ChannelOrder.rgba),
      image.width,
      image.height,
    );
  }
  return ReportRaster(
    img.encodeJpg(image, quality: 83),
    image.width,
    image.height,
  );
}

Future<ReportRaster> _photo(Uint8List bytes, int pinNumber) async {
  if (kIsWeb) {
    // Reject huge sources before the browser allocates a decoded bitmap.
    final header = img.findDecoderForData(bytes)?.startDecode(bytes);
    if (header == null) {
      throw FormatException(
        'The photo on pin $pinNumber could not be read. Use a JPEG, PNG or WebP photo.',
      );
    }
    if (header.width <= 0 ||
        header.height <= 0 ||
        header.width * header.height > 60000000) {
      throw FormatException(
        'A photo on pin $pinNumber is too large to export.',
      );
    }
    try {
      return await webPhoto(bytes, pinNumber);
    } catch (_) {
      // Keep the previous bounded rotated-JPEG decoder as a compatibility fallback.
      if (header is img.JpegInfo) {
        final oriented = orientedReportJpeg(bytes, header, pinNumber);
        if (oriented != null) return oriented;
      }
      throw FormatException(
        'The photo on pin $pinNumber could not be decoded. No report was saved.',
      );
    }
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final width = descriptor.width, height = descriptor.height;
      if (width <= 0 || height <= 0 || width * height > 60000000) {
        throw FormatException(
          'A photo on pin $pinNumber is too large to export.',
        );
      }
      final scale = math.min(1.0, 1200 / math.max(width, height));
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (width * scale).round()),
        targetHeight: math.max(1, (height * scale).round()),
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final rgba = await frame.image.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          );
          if (rgba == null) throw const FormatException();
          // Re-encode pixels, not the original file: location/EXIF metadata is not exported.
          return await _jpeg(
            img.Image.fromBytes(
              width: frame.image.width,
              height: frame.image.height,
              bytes: rgba.buffer,
              bytesOffset: rgba.offsetInBytes,
              order: img.ChannelOrder.rgba,
            ).convert(numChannels: 3),
          );
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } on FormatException {
    rethrow;
  } catch (_) {
    throw FormatException(
      'A photo on pin $pinNumber could not be decoded. No report was saved.',
    );
  } finally {
    buffer.dispose();
  }
}

typedef LocalEvidence = ({
  Uint8List bytes,
  List<Pin> pins,
  Map<String, List<Photo>> photos,
});

// One SQLite snapshot prevents a concurrent edit moving a note away from its photos.
Future<LocalEvidence> loadLocalEvidence(SiteStore store, Drawing drawing) =>
    store.transaction(() async {
      final row = await store
          .customSelect(
            '''SELECT length(d.data) AS plan_bytes, COUNT(ph.id) AS photo_count,
                COALESCE(SUM(length(ph.data)),0) AS photo_bytes
         FROM drawings d LEFT JOIN pins p ON p.drawing = d.id
         LEFT JOIN photos ph ON ph.pin = p.id WHERE d.id = ? GROUP BY d.id''',
            variables: [Variable(drawing.id)],
          )
          .getSingleOrNull();
      if (row == null) {
        throw const FormatException(
          'This inspection is no longer on this device.',
        );
      }
      if (row.read<int>('plan_bytes') + row.read<int>('photo_bytes') >
              _sourceLimit ||
          row.read<int>('photo_count') > 600) {
        throw const FormatException(
          'This draft is too large for on-device export (128 MiB or 600 photos). No notes or photos were removed.',
        );
      }
      final pins = await store.pins(drawing.id);
      if (pins.isEmpty) {
        throw const FormatException(
          'Save at least one observation before exporting.',
        );
      }
      if (pins.length > 500) {
        throw const FormatException(
          'On-device export supports up to 500 observations per draft.',
        );
      }
      final photos = <String, List<Photo>>{};
      for (final pin in pins) {
        photos[pin.id] = await store.photos(pin.id);
        if (pin.note.trim().isEmpty && photos[pin.id]!.isEmpty) {
          throw FormatException(
            'Pin ${pin.number} is empty. Add a note or photo before exporting.',
          );
        }
      }
      return (bytes: await store.pdf(drawing.id), pins: pins, photos: photos);
    });

Future<ReportSnapshot> readInspectionReport(
  SiteStore store,
  Drawing drawing, {
  void Function(int done, int total)? onRasterProgress,
}) async {
  final source = await loadLocalEvidence(store, drawing);
  await pdfrxFlutterInitialize();
  final doc = await PdfDocument.openData(source.bytes);
  try {
    final sheets = <ReportSheet>[];
    final crops = <String, ReportRaster>{};
    final pageNumbers = source.pins.map((pin) => pin.page).toSet().toList()
      ..sort();
    final rasterCount =
        pageNumbers.length +
        source.pins.length +
        source.photos.values.fold<int>(0, (n, photos) => n + photos.length);
    var encodedSize = 0;
    var kept = 0;
    ReportRaster keep(ReportRaster raster) {
      encodedSize += raster.jpeg.length;
      if (encodedSize > _outputImageLimit) {
        throw const FormatException(
          'This report exceeds the 64 MiB on-device image budget. No partial report was saved.',
        );
      }
      onRasterProgress?.call(++kept, rasterCount);
      return raster;
    }

    for (final number in pageNumbers) {
      if (number < 1 || number > doc.pages.length) {
        throw FormatException(
          'A pin refers to a missing drawing page ($number).',
        );
      }
      final page = doc.pages[number - 1];
      final scale = 1400 / math.max(page.width, page.height);
      final w = math.max(1, (page.width * scale).round());
      final h = math.max(1, (page.height * scale).round());
      final bitmap = await page.render(
        width: w,
        height: h,
        fullWidth: w.toDouble(),
        fullHeight: h.toDouble(),
        backgroundColor: 0xffffffff,
      );
      if (bitmap == null) {
        throw FormatException('Drawing page $number could not be rendered.');
      }
      try {
        final data = bitmap.pixels;
        final map = img.Image.fromBytes(
          width: bitmap.width,
          height: bitmap.height,
          bytes: data.buffer,
          bytesOffset: data.offsetInBytes,
          order: img.ChannelOrder.bgra,
        );
        final pagePins = source.pins.where((p) => p.page == number).toList();
        for (final pin in pagePins) {
          if (!pin.x.isFinite ||
              !pin.y.isFinite ||
              pin.x < 0 ||
              pin.x > 1 ||
              pin.y < 0 ||
              pin.y > 1) {
            throw FormatException('Pin ${pin.number} has an invalid position.');
          }
          final x = (pin.x * (map.width - 1)).round();
          final y = (pin.y * (map.height - 1)).round();
          final cw = math.min(400, map.width), ch = math.min(240, map.height);
          final left = (x - cw ~/ 2).clamp(0, map.width - cw);
          final top = (y - ch ~/ 2).clamp(0, map.height - ch);
          final crop = img.copyCrop(
            map,
            x: left,
            y: top,
            width: cw,
            height: ch,
          );
          _mark(crop, x - left, y - top, pin.number);
          crops[pin.id] = keep(await _jpeg(crop));
        }
        for (final pin in pagePins) {
          _mark(
            map,
            (pin.x * (map.width - 1)).round(),
            (pin.y * (map.height - 1)).round(),
            pin.number,
          );
        }
        sheets.add(ReportSheet(number, keep(await _jpeg(map))));
      } finally {
        bitmap.dispose();
      }
      await Future<void>.delayed(Duration.zero);
    }
    final findings = <ReportFinding>[];
    for (final pin in source.pins) {
      final photos = <ReportRaster>[];
      for (final photo in source.photos[pin.id]!) {
        photos.add(keep(await _photo(photo.bytes, pin.number)));
        await Future<void>.delayed(Duration.zero);
      }
      findings.add(
        ReportFinding(
          pin.number,
          pin.page,
          pin.x,
          pin.y,
          pin.note,
          crops[pin.id]!,
          photos,
        ),
      );
    }
    return ReportSnapshot(
      drawing.name,
      DateTime.now().toUtc(),
      sheets,
      findings,
    );
  } finally {
    await doc.dispose();
  }
}

void _mark(img.Image map, int x, int y, int number) {
  final blue = img.ColorRgb8(19, 64, 115);
  final white = img.ColorRgb8(255, 255, 255);
  // A dot stays on the exact point. Shift the label inwards at sheet edges.
  final label = number.toString();
  final labelW = 11 + 9 * label.length;
  final left = (x + 4).clamp(0, math.max(0, map.width - labelW - 1)).toInt();
  final top = (y - 24).clamp(0, math.max(0, map.height - 22)).toInt();
  img.fillCircle(map, x: x, y: y, radius: 5, color: white);
  img.fillCircle(map, x: x, y: y, radius: 3, color: blue);
  img.fillRect(
    map,
    x1: left,
    y1: top,
    x2: left + labelW,
    y2: top + 20,
    color: blue,
  );
  img.drawString(
    map,
    label,
    font: img.arial14,
    x: left + 4,
    y: top + 1,
    color: white,
  );
}
