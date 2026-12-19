import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'report_data.dart';

Future<Uint8List> writeReportPdf(
  ReportSnapshot report,
  ReportPaper paper,
  ByteData fontData,
) async {
  final font = pw.Font.ttf(fontData);
  final pdf = pw.Document(
    title: 'Structural inspection — draft',
    author: 'Inspector Assistant',
    theme: pw.ThemeData.withFont(base: font, bold: font),
  );
  final size = paper == ReportPaper.a4
      ? PdfPageFormat.a4
      : PdfPageFormat.letter;
  const margin = 38.0;
  const navy = PdfColor.fromInt(0xff163c54);
  const blue = PdfColor.fromInt(0xff204d86);
  final width = size.width - 2 * margin;
  pw.TextStyle style(double n, [PdfColor color = navy]) =>
      pw.TextStyle(font: font, fontSize: n, color: color);
  pw.Widget header() => pw.Row(
    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
    children: [
      pw.Text('STRUCTURAL INSPECTION', style: style(9)),
      pw.Text('DRAFT  /  FOR REVIEW', style: style(9, blue)),
    ],
  );
  pw.Widget footer(pw.Context ctx) => pw.Align(
    alignment: pw.Alignment.centerRight,
    child: pw.Text(
      'Page ${ctx.pageNumber} of ${ctx.pagesCount}',
      style: style(9),
    ),
  );
  final theme = pw.PageTheme(
    pageFormat: size,
    margin: const pw.EdgeInsets.all(margin),
  );
  pw.Widget illustration(ReportRaster raster, double height) => pw.Image(
    pw.MemoryImage(raster.jpeg),
    width: width,
    height: height,
    fit: pw.BoxFit.contain,
  );

  pdf.addPage(
    pw.MultiPage(
      pageTheme: theme,
      header: (_) => header(),
      footer: footer,
      build: (_) => [
        pw.SizedBox(height: 46),
        pw.Text('Inspection record', style: style(30)),
        pw.SizedBox(height: 10),
        pw.Text(
          report.drawing,
          style: style(18),
          textDirection: rightToLeft(report.drawing)
              ? pw.TextDirection.rtl
              : pw.TextDirection.ltr,
        ),
        pw.SizedBox(height: 24),
        pw.Text(
          'Prepared ${report.date} UTC   |   ${report.findings.length} observations',
          style: style(11),
        ),
        pw.Divider(color: blue),
        pw.SizedBox(height: 18),
        pw.Text(
          report.introduction,
          style: style(12),
          overflow: pw.TextOverflow.span,
        ),
      ],
    ),
  );

  for (final sheet in report.sheets) {
    final raster = sheet.marked;
    final scale = math.min(
      width / raster.width,
      (size.height - 185) / raster.height,
    );
    final w = raster.width * scale, h = raster.height * scale;
    final pins = report.findings.where((p) => p.page == sheet.page);
    pdf.addPage(
      pw.Page(
        pageTheme: theme,
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            header(),
            pw.SizedBox(height: 18),
            pw.Anchor(
              name: 'sheet-${sheet.page}',
              child: pw.Text('Drawing page ${sheet.page}', style: style(20)),
            ),
            pw.Text(
              'Select a numbered point to read its observation.',
              style: style(10),
            ),
            pw.SizedBox(height: 12),
            pw.Stack(
              children: [
                pw.Image(pw.MemoryImage(raster.jpeg), width: w, height: h),
                for (final pin in pins)
                  pw.Positioned(
                    left: (pin.x * w - 8).clamp(0.0, math.max(0.0, w - 22)),
                    top: (pin.y * h - 15).clamp(0.0, math.max(0.0, h - 22)),
                    child: pw.Link(
                      destination: 'pin-${pin.number}',
                      child: pw.SizedBox(
                        width: math.min(22.0, w),
                        height: math.min(22.0, h),
                      ),
                    ),
                  ),
              ],
            ),
            pw.Spacer(),
            footer(ctx),
          ],
        ),
      ),
    );
  }

  for (final pin in report.findings) {
    pdf.addPage(
      pw.MultiPage(
        pageTheme: theme,
        maxPages: 200,
        header: (_) => header(),
        footer: footer,
        build: (_) => [
          pw.SizedBox(height: 17),
          pw.Anchor(
            name: 'pin-${pin.number}',
            child: pw.Text('Pin ${pin.number}', style: style(22)),
          ),
          pw.Link(
            destination: 'sheet-${pin.page}',
            child: pw.Text(
              'Back to drawing page ${pin.page}',
              style: style(10, blue),
            ),
          ),
          pw.Divider(color: blue),
          pw.SizedBox(height: 8),
          pw.Text(
            pin.note.trim().isEmpty
                ? 'Photographic record; no written note.'
                : pin.note,
            style: style(12),
            textDirection: rightToLeft(pin.note)
                ? pw.TextDirection.rtl
                : pw.TextDirection.ltr,
            overflow: pw.TextOverflow.span,
          ),
          pw.SizedBox(height: 10),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('Location on drawing page ${pin.page}', style: style(10)),
              pw.SizedBox(height: 4),
              illustration(pin.crop, 105),
            ],
          ),
          for (var i = 0; i < pin.photos.length; i++)
            pw.Inseparable(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(height: 10),
                  pw.Text(photoLabel(pin.number, i), style: style(10)),
                  pw.SizedBox(height: 4),
                  illustration(pin.photos[i], 195),
                ],
              ),
            ),
        ],
      ),
    );
  }
  return pdf.save();
}
