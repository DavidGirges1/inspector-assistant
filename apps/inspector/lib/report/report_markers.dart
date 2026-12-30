import 'dart:math' as math;

import 'package:image/image.dart' as img;

/// Pixel coordinates on the *displayed* rendered page, with top-left origin.
/// The anchor is immutable; a callout's circular badge may be displaced only
/// to fit the page or avoid hiding another observation.
class RasterAnchor {
  const RasterAnchor(this.id, this.number, this.x, this.y);
  final String id;
  final int number, x, y;

  factory RasterAnchor.normalized(
    String id,
    int number,
    double x,
    double y,
    int width,
    int height,
  ) {
    if (!x.isFinite || !y.isFinite || x < 0 || x > 1 || y < 0 || y > 1) {
      throw FormatException('Pin $number has an invalid position.');
    }
    return RasterAnchor(
      id,
      number,
      (x * (width - 1)).round(),
      (y * (height - 1)).round(),
    );
  }
}

class RasterMarker {
  const RasterMarker(this.anchor, this.x, this.y, this.radius);
  final RasterAnchor anchor;
  final int x, y, radius;
  bool get displaced => x != anchor.x || y != anchor.y;

  // Pixel rectangle including the contrasting outer ring. The PDF link uses
  // these exact normalized bounds, not the original (possibly offset) anchor.
  ({double left, double top, double width, double height}) bounds(
    int width,
    int height,
  ) => (
    left: (x - radius) / width,
    top: (y - radius) / height,
    width: (2 * radius + 1) / width,
    height: (2 * radius + 1) / height,
  );
}

class _Spatial<T> {
  _Spatial(this.cell, this.xOf, this.yOf);
  final int cell;
  final int Function(T) xOf, yOf;
  final buckets = <(int, int), List<T>>{};
  void add(T p) =>
      buckets.putIfAbsent((xOf(p) ~/ cell, yOf(p) ~/ cell), () => []).add(p);
  Iterable<T> near(int x, int y) sync* {
    final cx = x ~/ cell, cy = y ~/ cell;
    for (var i = cx - 1; i <= cx + 1; i++) {
      for (var j = cy - 1; j <= cy + 1; j++) {
        yield* buckets[(i, j)] ?? const [];
      }
    }
  }
}

int _distance2(int x, int y, int ax, int ay) =>
    (x - ax) * (x - ax) + (y - ay) * (y - ay);

/// Place readable circles deterministically, preferring the true anchor.
/// Leaders preserve the location if any label needs to move. A densely
/// annotated sheet can reduce all badges modestly rather than hide a pin.
List<RasterMarker> planReportMarkers(
  int width,
  int height,
  List<RasterAnchor> anchors, {
  int preferredRadius = 28,
}) {
  if (anchors.isEmpty) return [];
  if (anchors.any((p) => p.x < 0 || p.y < 0 || p.x >= width || p.y >= height)) {
    throw const FormatException(
      'An observation lies outside its rendered drawing.',
    );
  }
  final ordered = [...anchors]
    ..sort((a, b) {
      final n = a.number.compareTo(b.number);
      return n == 0 ? a.id.compareTo(b.id) : n;
    });
  final maximum = math.min(preferredRadius, (math.min(width, height) - 3) ~/ 2);
  for (var radius = maximum; radius >= 10; radius -= 4) {
    final planned = _tryLayout(width, height, ordered, radius);
    if (planned != null) return planned;
  }
  // A mathematically impossible sheet is not silently delivered with hidden
  // badges. The inspection remains unchanged and can be reviewed/exported later.
  throw const FormatException(
    'This drawing is too narrow or densely marked to create a legible annotated report. No observations were changed.',
  );
}

List<RasterMarker>? _tryLayout(
  int width,
  int height,
  List<RasterAnchor> anchors,
  int r,
) {
  final badgeGap = 2 * r + 5;
  final anchorGap = r + 6;
  final anchorGrid = _Spatial<RasterAnchor>(badgeGap, (p) => p.x, (p) => p.y);
  final labelGrid = _Spatial<RasterMarker>(badgeGap, (p) => p.x, (p) => p.y);
  for (final p in anchors) {
    anchorGrid.add(p);
  }
  final planned = <RasterMarker>[];
  final minX = r, maxX = width - 1 - r;
  final minY = r, maxY = height - 1 - r;
  bool fits(int x, int y, RasterAnchor anchor) {
    if (x < minX || y < minY || x > maxX || y > maxY) return false;
    for (final near in anchorGrid.near(x, y)) {
      // The only dot a centered badge may cover is its own exclusive anchor.
      if (near.id == anchor.id && x == anchor.x && y == anchor.y) continue;
      if (_distance2(x, y, near.x, near.y) < anchorGap * anchorGap) {
        return false;
      }
    }
    for (final near in labelGrid.near(x, y)) {
      if (_distance2(x, y, near.x, near.y) < badgeGap * badgeGap) return false;
    }
    return true;
  }

  for (final a in anchors) {
    (int, int)? location;
    void offer(int x, int y) {
      final cx = x.clamp(minX, maxX), cy = y.clamp(minY, maxY);
      if (fits(cx, cy, a)) location ??= (cx, cy);
    }

    offer(a.x, a.y);
    // Prefer the nearest practical leader. 16 radial candidates balance
    // predictable reading with modest work even for hundreds of observations.
    for (
      var distance = anchorGap;
      location == null && distance <= math.min(400, math.max(width, height));
      distance += math.max(6, r ~/ 2)
    ) {
      for (var i = 0; i < 16 && location == null; i++) {
        final angle = i * math.pi / 8;
        offer(
          a.x + (math.cos(angle) * distance).round(),
          a.y + (math.sin(angle) * distance).round(),
        );
      }
    }
    if (location == null) {
      // Rare very dense clusters: find the closest free grid point rather
      // than paint on top of an already numbered pin.
      int? best;
      final step = math.max(4, r ~/ 2);
      for (var y = minY; y <= maxY; y += step) {
        for (var x = minX; x <= maxX; x += step) {
          final d = _distance2(x, y, a.x, a.y);
          if ((best == null || d < best) && fits(x, y, a)) {
            best = d;
            location = (x, y);
          }
        }
      }
    }
    if (location == null) return null;
    final marker = RasterMarker(a, location!.$1, location!.$2, r);
    planned.add(marker);
    labelGrid.add(marker);
  }
  return planned;
}

final _blue = img.ColorRgb8(23, 82, 138);
final _white = img.ColorRgb8(255, 255, 255);

/// Leaders are drawn before circles/dots so no line obliterates another label.
/// A white edge makes every marker readable against both dark and light CAD ink.
void paintReportMarkers(img.Image page, List<RasterMarker> markers) {
  for (final m in markers.where((m) => m.displaced)) {
    img.drawLine(
      page,
      x1: m.anchor.x,
      y1: m.anchor.y,
      x2: m.x,
      y2: m.y,
      color: _white,
      thickness: 5,
      antialias: true,
    );
    img.drawLine(
      page,
      x1: m.anchor.x,
      y1: m.anchor.y,
      x2: m.x,
      y2: m.y,
      color: _blue,
      thickness: 2.5,
      antialias: true,
    );
  }
  for (final m in markers) {
    img.fillCircle(
      page,
      x: m.x,
      y: m.y,
      radius: m.radius,
      color: _white,
      antialias: true,
    );
    img.fillCircle(
      page,
      x: m.x,
      y: m.y,
      radius: m.radius - 2,
      color: _blue,
      antialias: true,
    );
    _label(page, m);
  }
  for (final m in markers.where((m) => m.displaced)) {
    img.fillCircle(
      page,
      x: m.anchor.x,
      y: m.anchor.y,
      radius: 5,
      color: _white,
      antialias: true,
    );
    img.fillCircle(
      page,
      x: m.anchor.x,
      y: m.anchor.y,
      radius: 3,
      color: _blue,
      antialias: true,
    );
  }
}

void _label(img.Image page, RasterMarker marker) {
  final label = marker.anchor.number.toString();
  final font = img.arial24;
  var advance = 0, left = 0, top = 1000, right = 0, bottom = 0;
  for (final c in label.codeUnits) {
    final glyph = font.characters[c]!;
    left = math.min(left, advance + glyph.xOffset);
    right = math.max(right, advance + glyph.xOffset + glyph.width);
    top = math.min(top, glyph.yOffset);
    bottom = math.max(bottom, glyph.yOffset + glyph.height);
    advance += glyph.xAdvance;
  }
  var text = img.Image(
    width: math.max(1, right - left),
    height: math.max(1, bottom - top),
    numChannels: 4,
  );
  img.drawString(text, label, font: font, x: -left, y: -top, color: _white);
  final inner = marker.radius - 3;
  // Fit inside the actual circular boundary, not its bounding square.
  final scale = math.min(
    1.0,
    2 * inner / math.sqrt(text.width * text.width + text.height * text.height),
  );
  if (scale < 1) {
    text = img.copyResize(
      text,
      width: math.max(1, (text.width * scale).floor()),
      height: math.max(1, (text.height * scale).floor()),
      interpolation: img.Interpolation.average,
    );
  }
  img.compositeImage(
    page,
    text,
    dstX: marker.x - text.width ~/ 2,
    dstY: marker.y - text.height ~/ 2,
  );
}
