import 'dart:typed_data';

/// Only values from one committed local inspection enter the report.
class ReportSnapshot {
  ReportSnapshot(this.drawing, this.preparedUtc, this.sheets, this.findings);
  final String drawing;
  final DateTime preparedUtc;
  final List<ReportSheet> sheets;
  final List<ReportFinding> findings;

  String get date => preparedUtc.toUtc().toIso8601String().substring(0, 10);
  String get introduction =>
      'This draft records the observations entered against $drawing. '
      'Numbers on the drawing sheets correspond to the notes and photographs '
      'that follow. Review the record before issuing it to a contractor.';
}

enum ReportPaper { a4, letter }

class ReportRaster {
  ReportRaster(this.jpeg, this.width, this.height);
  final Uint8List jpeg;
  final int width;
  final int height;
}

class ReportSheet {
  ReportSheet(this.page, this.marked);
  final int page;
  final ReportRaster marked;
}

/// Visible numbered badge bounds on the full marked drawing raster. The source
/// pin anchor remains [ReportFinding.x]/[ReportFinding.y] even when a leader
/// moves a label away from an edge or overlapping pin.
class ReportMarkerBounds {
  const ReportMarkerBounds(this.left, this.top, this.width, this.height);

  final double left;
  final double top;
  final double width;
  final double height;
}

class ReportFinding {
  ReportFinding(
    this.number,
    this.page,
    this.x,
    this.y,
    this.note,
    this.crop,
    this.photos, {
    this.marker,
  });
  final int number;
  final int page;
  final double x;
  final double y;
  final String note;
  final ReportRaster crop;
  final List<ReportRaster> photos;
  final ReportMarkerBounds? marker;
}

String photoLabel(int pin, int index) {
  var n = index + 1;
  var letters = '';
  while (n > 0) {
    n--;
    letters = String.fromCharCode(65 + n % 26) + letters;
    n ~/= 26;
  }
  return 'Photo $pin$letters';
}

bool rightToLeft(String text) {
  for (final unit in text.runes) {
    if (unit >= 0x590 && unit <= 0x8ff) return true;
    if ((unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a)) {
      return false;
    }
  }
  return false;
}
