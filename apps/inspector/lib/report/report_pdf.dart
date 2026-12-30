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
  // The bundled Unicode font preserves the source text. The built-in bold face
  // is used only for authored Latin document headings and navigation labels.
  final headingFont = pw.Font.helveticaBold();
  final pdf = pw.Document(
    title: 'Structural inspection — draft',
    author: 'Inspector Assistant',
    theme: pw.ThemeData.withFont(base: font, bold: headingFont),
  );
  final size = paper == ReportPaper.a4
      ? PdfPageFormat.a4
      : PdfPageFormat.letter;
  const margin = 34.0;
  const ink = PdfColor.fromInt(0xff172e3c);
  const blue = PdfColor.fromInt(0xff17528a);
  const muted = PdfColor.fromInt(0xff485e6a);
  const rule = PdfColor.fromInt(0xffd3dce1);
  const tint = PdfColor.fromInt(0xfff1f5f7);
  final width = size.width - 2 * margin;
  const gap = 14.0;
  final half = (width - gap) / 2;

  pw.TextStyle style(double n, [PdfColor color = ink]) =>
      pw.TextStyle(font: font, fontSize: n, color: color, lineSpacing: 2);
  pw.TextStyle title(double n, [PdfColor color = ink]) =>
      pw.TextStyle(font: headingFont, fontSize: n, color: color);
  pw.Widget line() => pw.Container(height: .7, color: rule);
  pw.Widget small(String text) => pw.Text(text, style: style(9.5, muted));
  // package:pdf applies its Unicode bidi and Arabic shaping only on its RTL
  // layout path. Mixed English/Arabic paragraphs also need that path; their
  // visual alignment still follows the first strong source character.
  bool needsBidi(String text) => text.runes.any(
    (r) =>
        (r >= 0x0590 && r <= 0x08ff) ||
        (r >= 0xfb1d && r <= 0xfdff) ||
        (r >= 0xfe70 && r <= 0xfefc),
  );
  pw.TextDirection direction(String text) =>
      needsBidi(text) ? pw.TextDirection.rtl : pw.TextDirection.ltr;
  pw.TextAlign alignment(String text) =>
      rightToLeft(text) ? pw.TextAlign.right : pw.TextAlign.left;

  // The pdf widget's RTL wrapper applies bidi to an entire paragraph before
  // automatic wrapping, which reverses the order of wrapped lines in mixed
  // Latin/Arabic paragraphs. Break logical source lines FIRST using the actual
  // bundled font metrics; then let the package's supported bidi path shape
  // and reorder EACH resulting line. Never reverse source letters or words.
  String bidiLines(
    pw.Context context,
    String source,
    double maxWidth,
    double fontSize,
  ) {
    final metricsFont = font.getFont(context);
    // Arabic shaping can change advances. Reserve breathing room for joining,
    // bidi punctuation and the PDF widget's own spacing calculation.
    final limit = maxWidth * .84;
    double measured(String value) {
      final m = metricsFont.stringMetrics(value);
      return math.max(m.width, m.advanceWidth) * fontSize;
    }

    final lines = <String>[];
    for (final paragraph
        in source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
      var line = '';
      var used = 0.0;
      var spaces = '';
      // Keep the original paragraph embedding direction on continuation
      // lines that happen to begin with a number or the other script. These
      // standard zero-width Unicode bidi marks affect layout only.
      final marker = rightToLeft(paragraph) ? '\u200f' : '\u200e';
      void flush() {
        lines.add(line.isEmpty ? line : '$marker$line');
        line = '';
        used = 0;
      }

      for (final match in RegExp(r'\s+|\S+').allMatches(paragraph)) {
        final token = match.group(0)!;
        if (token.trim().isEmpty) {
          spaces += token;
          continue;
        }
        final spaceWidth = measured(spaces);
        final tokenWidth = measured(token);
        if (line.isNotEmpty && used + spaceWidth + tokenWidth > limit) {
          // Preserve source whitespace at the logical line boundary.
          line += spaces;
          spaces = '';
          flush();
        }
        if (tokenWidth <= limit) {
          line += spaces + token;
          used += measured(spaces) + tokenWidth;
        } else {
          // Even a pasted unbroken identifier must not run beyond the paper.
          // Break logically at character boundaries, without dropping runes.
          line += spaces;
          used += measured(spaces);
          for (final rune in token.runes) {
            final char = String.fromCharCode(rune);
            final advance = measured(char);
            if (line.isNotEmpty && used + advance > limit) flush();
            line += char;
            used += advance;
          }
        }
        spaces = '';
      }
      line += spaces;
      flush();
    }
    return lines.join('\n');
  }

  pw.Widget sourceText(
    pw.Context context,
    String value,
    double fontSize,
    double maxWidth,
  ) {
    final bidi = needsBidi(value);
    return pw.Text(
      bidi ? bidiLines(context, value, maxWidth, fontSize) : value,
      style: style(fontSize),
      textDirection: direction(value),
      textAlign: alignment(value),
      softWrap: !bidi,
      overflow: pw.TextOverflow.span,
    );
  }

  pw.Widget header([String? context]) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Text(context ?? 'STRUCTURAL INSPECTION', style: title(9)),
          pw.Text('DRAFT FOR REVIEW', style: title(9, blue)),
        ],
      ),
      pw.SizedBox(height: 7),
      line(),
    ],
  );

  pw.Widget footer(pw.Context ctx) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      line(),
      pw.SizedBox(height: 6),
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          small('Inspection record'),
          small('Page ${ctx.pageNumber} of ${ctx.pagesCount}'),
        ],
      ),
    ],
  );

  pw.PageTheme pageTheme(PdfPageFormat format, [double inset = margin]) =>
      pw.PageTheme(
        pageFormat: format,
        margin: pw.EdgeInsets.all(inset),
        theme: pw.ThemeData.withFont(base: font, bold: headingFont),
      );
  final theme = pageTheme(size);
  pw.Widget reference(String destination, String label) => pw.Link(
    destination: destination,
    child: pw.Text(label, style: title(10, blue)),
  );

  final observations = report.findings.length;
  final photos = report.findings.fold<int>(0, (n, p) => n + p.photos.length);
  String count(int n, String singular) => '$n $singular${n == 1 ? '' : 's'}';

  pw.Widget metric(int value, String label) => pw.Expanded(
    child: pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text('$value', style: title(25, blue)),
          pw.SizedBox(height: 3),
          pw.Text(label, style: style(10, muted)),
        ],
      ),
    ),
  );

  pw.Widget fieldCell(pw.Widget child) =>
      pw.Padding(padding: const pw.EdgeInsets.all(8), child: child);
  pw.TableRow tableHeading(List<String> labels) => pw.TableRow(
    repeat: true,
    decoration: const pw.BoxDecoration(color: tint),
    children: [
      for (final value in labels) fieldCell(pw.Text(value, style: title(10))),
    ],
  );
  pw.Widget table(
    List<pw.TableRow> rows,
    Map<int, pw.TableColumnWidth> columns,
  ) => pw.Table(
    columnWidths: columns,
    border: const pw.TableBorder(
      bottom: pw.BorderSide(color: rule, width: .7),
      horizontalInside: pw.BorderSide(color: rule, width: .6),
    ),
    children: rows,
  );

  // The opening page is a useful field reference rather than a largely empty
  // title page: actual counts, marked source sheets and a linked pin register.
  pdf.addPage(
    pw.MultiPage(
      maxPages: 200,
      pageTheme: theme,
      header: (_) => header(),
      footer: footer,
      build: (context) => [
        pw.SizedBox(height: 24),
        pw.Container(width: 45, height: 4, color: blue),
        pw.SizedBox(height: 13),
        pw.Text('Inspection record', style: title(34)),
        pw.SizedBox(height: 8),
        sourceText(context, report.drawing, 18, width),
        pw.SizedBox(height: 11),
        small('Prepared ${report.date} UTC'),
        pw.SizedBox(height: 22),
        pw.Container(
          decoration: const pw.BoxDecoration(
            color: tint,
            border: pw.Border(
              top: pw.BorderSide(color: rule, width: .7),
              bottom: pw.BorderSide(color: rule, width: .7),
            ),
          ),
          child: pw.Row(
            children: [
              metric(report.sheets.length, 'Marked sheets'),
              metric(observations, 'Observations'),
              metric(photos, 'Photographs'),
            ],
          ),
        ),
        pw.SizedBox(height: 17),
        pw.Text(
          'Numbers on the drawings identify the recorded observations and their photographs. Review this draft before issuing it.',
          style: style(11),
          overflow: pw.TextOverflow.span,
        ),
        pw.SizedBox(height: 17),
        pw.NewPage(freeSpace: 86),
        pw.Text('Drawing register', style: title(17)),
        pw.SizedBox(height: 6),
        table(
          [
            tableHeading(['Source sheet', 'Observations', 'Photographs']),
            for (final sheet in report.sheets)
              pw.TableRow(
                children: [
                  fieldCell(
                    reference(
                      'sheet-${sheet.page}',
                      'Drawing page ${sheet.page}',
                    ),
                  ),
                  fieldCell(
                    pw.Text(
                      '${report.findings.where((pin) => pin.page == sheet.page).length}',
                      style: style(11),
                    ),
                  ),
                  fieldCell(
                    pw.Text(
                      '${report.findings.where((pin) => pin.page == sheet.page).fold<int>(0, (n, pin) => n + pin.photos.length)}',
                      style: style(11),
                    ),
                  ),
                ],
              ),
          ],
          const {
            0: pw.FlexColumnWidth(1.7),
            1: pw.FlexColumnWidth(1),
            2: pw.FlexColumnWidth(1),
          },
        ),
        pw.SizedBox(height: 18),
        pw.NewPage(freeSpace: 86),
        pw.Text('Observation register', style: title(17)),
        pw.SizedBox(height: 6),
        table(
          [
            tableHeading(['Reference', 'Source sheet', 'Evidence']),
            for (final pin in report.findings)
              pw.TableRow(
                children: [
                  fieldCell(
                    reference('pin-${pin.number}', 'Pin ${pin.number}'),
                  ),
                  fieldCell(
                    reference('sheet-${pin.page}', 'Drawing page ${pin.page}'),
                  ),
                  fieldCell(
                    pw.Text(
                      pin.photos.isEmpty
                          ? 'Written note'
                          : pin.note.trim().isEmpty
                          ? count(pin.photos.length, 'photo')
                          : 'Note + ${count(pin.photos.length, 'photo')}',
                      style: style(10.5),
                    ),
                  ),
                ],
              ),
          ],
          const {
            0: pw.FlexColumnWidth(1),
            1: pw.FlexColumnWidth(1.3),
            2: pw.FlexColumnWidth(1.5),
          },
        ),
      ],
    ),
  );

  for (final sheet in report.sheets) {
    final raster = sheet.marked;
    final pins = report.findings.where((p) => p.page == sheet.page).toList();
    // Retain physical paper size but orient it with the source artwork. No
    // cropping, rescaling of coordinates or invented drawing annotations.
    final paperSize = raster.width > raster.height ? size.landscape : size;
    const inset = 26.0;
    final scale = math.min(
      (paperSize.width - 2 * inset) / raster.width,
      (paperSize.height - 2 * inset - 122) / raster.height,
    );
    final w = raster.width * scale, h = raster.height * scale;
    pw.Widget markerLink(ReportFinding pin) {
      final m = pin.marker;
      // Older in-memory snapshots without the visible marker geometry still
      // have a safe centered link. Actual exports always use marker bounds.
      final hitW = m == null ? math.min(22.0, w) : m.width * w;
      final hitH = m == null ? math.min(22.0, h) : m.height * h;
      final left = m == null ? pin.x * w - hitW / 2 : m.left * w;
      final top = m == null ? pin.y * h - hitH / 2 : m.top * h;
      return pw.Positioned(
        left: left.clamp(0.0, math.max(0.0, w - hitW)),
        top: top.clamp(0.0, math.max(0.0, h - hitH)),
        child: pw.Link(
          destination: 'pin-${pin.number}',
          child: pw.SizedBox(width: hitW, height: hitH),
        ),
      );
    }

    pdf.addPage(
      pw.Page(
        pageTheme: pageTheme(paperSize, inset),
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            header(),
            pw.SizedBox(height: 9),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Anchor(
                  name: 'sheet-${sheet.page}',
                  child: pw.Text(
                    'Drawing page ${sheet.page}',
                    style: title(24),
                  ),
                ),
                small(count(pins.length, 'observation')),
              ],
            ),
            pw.SizedBox(height: 3),
            small('Select a numbered marker to read its observation.'),
            pw.SizedBox(height: 10),
            pw.Spacer(),
            pw.Center(
              child: pw.Stack(
                children: [
                  pw.Image(pw.MemoryImage(raster.jpeg), width: w, height: h),
                  for (final pin in pins) markerLink(pin),
                ],
              ),
            ),
            pw.Spacer(),
            pw.SizedBox(height: 7),
            footer(ctx),
          ],
        ),
      ),
    );
  }

  pw.Widget imagePanel(
    ReportRaster raster,
    String label,
    double maxWidth,
    double maxHeight,
  ) {
    final scale = math.min(maxWidth / raster.width, maxHeight / raster.height);
    final w = raster.width * scale, h = raster.height * scale;
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Text(label, style: title(10.5)),
        pw.SizedBox(height: 6),
        pw.Center(
          child: pw.Container(
            decoration: const pw.BoxDecoration(
              border: pw.Border.fromBorderSide(
                pw.BorderSide(color: rule, width: .6),
              ),
            ),
            child: pw.Image(
              pw.MemoryImage(raster.jpeg),
              width: w,
              height: h,
              fit: pw.BoxFit.contain,
            ),
          ),
        ),
      ],
    );
  }

  pw.Widget observationHeading(ReportFinding pin) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Anchor(
            name: 'pin-${pin.number}',
            child: pw.Text('Pin ${pin.number}', style: title(24)),
          ),
          reference('sheet-${pin.page}', 'Back to drawing page ${pin.page}'),
        ],
      ),
      pw.SizedBox(height: 7),
      pw.Container(height: 1.2, color: blue),
      pw.SizedBox(height: 13),
    ],
  );
  String note(ReportFinding pin) => pin.note.trim().isEmpty
      ? 'Photographic record; no written note.'
      : pin.note;
  pw.Widget noteLabel() => pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 6),
    child: pw.Text('Observation', style: title(10.5)),
  );
  pw.Widget noteText(pw.Context context, ReportFinding pin, double maxWidth) =>
      sourceText(context, note(pin), 12, maxWidth);
  // A short note can sit beside its own location crop. Longer or multiline
  // notes flow across pages without being trapped inside a fixed-height row.
  bool compact(ReportFinding pin) =>
      note(pin).runes.length <= 230 && '\n'.allMatches(note(pin)).length <= 3;

  pw.Widget compactContent(pw.Context context, ReportFinding pin) =>
      pw.Inseparable(
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            observationHeading(pin),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [noteLabel(), noteText(context, pin, half)],
                  ),
                ),
                pw.SizedBox(width: gap),
                pw.Expanded(
                  child: imagePanel(
                    pin.crop,
                    'Location on drawing page ${pin.page}',
                    half - 2,
                    180,
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 18),
          ],
        ),
      );

  List<pw.Widget> photoContent(ReportFinding pin) {
    final children = <pw.Widget>[];
    List<pw.Widget> heading(int index) => [
      if (index == 0) ...[
        pw.Text('Photographic evidence', style: title(15)),
        pw.SizedBox(height: 8),
      ],
    ];
    for (var i = 0; i < pin.photos.length; i++) {
      final first = pin.photos[i];
      final pair =
          i + 1 < pin.photos.length &&
          first.width >= first.height &&
          pin.photos[i + 1].width >= pin.photos[i + 1].height;
      if (pair) {
        final second = pin.photos[i + 1];
        children.add(
          pw.Inseparable(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                ...heading(i),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Expanded(
                      child: imagePanel(
                        first,
                        photoLabel(pin.number, i),
                        half - 2,
                        220,
                      ),
                    ),
                    pw.SizedBox(width: gap),
                    pw.Expanded(
                      child: imagePanel(
                        second,
                        photoLabel(pin.number, i + 1),
                        half - 2,
                        220,
                      ),
                    ),
                  ],
                ),
                pw.SizedBox(height: 12),
              ],
            ),
          ),
        );
        i++;
      } else {
        children.add(
          pw.Inseparable(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                ...heading(i),
                imagePanel(first, photoLabel(pin.number, i), width - 2, 315),
                pw.SizedBox(height: 12),
              ],
            ),
          ),
        );
      }
    }
    return children;
  }

  // Group consecutive compact text-only records. Photographic records and
  // longer flowing notes retain their own running pin context, so evidence on
  // continuation pages cannot be mistaken for an adjacent observation.
  for (var i = 0; i < report.findings.length;) {
    final pin = report.findings[i];
    if (compact(pin) && pin.photos.isEmpty) {
      final group = <ReportFinding>[];
      do {
        group.add(report.findings[i++]);
      } while (i < report.findings.length &&
          compact(report.findings[i]) &&
          report.findings[i].photos.isEmpty);
      pdf.addPage(
        pw.MultiPage(
          pageTheme: theme,
          maxPages: 200,
          header: (_) => header(),
          footer: footer,
          build: (context) => [
            pw.SizedBox(height: 15),
            for (final item in group) compactContent(context, item),
          ],
        ),
      );
      continue;
    }

    pdf.addPage(
      pw.MultiPage(
        pageTheme: theme,
        maxPages: 200,
        header: (_) => header('STRUCTURAL INSPECTION  /  PIN ${pin.number}'),
        footer: footer,
        build: (context) => [
          pw.SizedBox(height: 15),
          if (compact(pin))
            compactContent(context, pin)
          else ...[
            pw.Inseparable(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [observationHeading(pin), noteLabel()],
              ),
            ),
            noteText(context, pin, width),
            pw.SizedBox(height: 15),
            pw.Inseparable(
              child: imagePanel(
                pin.crop,
                'Location on drawing page ${pin.page}',
                width - 2,
                200,
              ),
            ),
            pw.SizedBox(height: 18),
          ],
          ...photoContent(pin),
        ],
      ),
    );
    i++;
  }
  return pdf.save();
}
