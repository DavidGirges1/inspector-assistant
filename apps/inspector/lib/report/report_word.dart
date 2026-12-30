import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'report_data.dart';

const _xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const _rel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _rels = 'http://schemas.openxmlformats.org/package/2006/relationships';
const _types = 'http://schemas.openxmlformats.org/package/2006/content-types';
const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const _ink = '172E3C', _blue = '17528A', _muted = '435B68', _rule = 'D3DCE1';
const _margin = 800; // twips; 40 pt, consistent on both paper sizes.

String _escape(String text) {
  if (text.runes.any(
    (r) =>
        (r < 32 && r != 9 && r != 10 && r != 13) || r == 0xfffe || r == 0xffff,
  )) {
    throw const FormatException(
      'A note or filename contains an unsupported control character. Edit it before exporting.',
    );
  }
  return const HtmlEscape(HtmlEscapeMode.element).convert(text);
}

String _run(
  String text, {
  int size = 22,
  bool bold = false,
  bool rtl = false,
  String color = _ink,
  bool underline = false,
}) {
  final lines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  final body = lines
      .map(
        (s) => s
            .split('\t')
            .map((part) => '<w:t xml:space="preserve">${_escape(part)}</w:t>')
            .join('<w:tab/>'),
      )
      .join('<w:br/>');
  return '<w:r><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/>'
      '${bold ? '<w:b/><w:bCs/>' : ''}'
      '<w:color w:val="$color"/><w:sz w:val="$size"/><w:szCs w:val="$size"/>'
      '${underline ? '<w:u w:val="single"/>' : ''}${rtl ? '<w:rtl/>' : ''}</w:rPr>$body</w:r>';
}

String _paragraph(
  String runs, {
  String? style,
  bool rtl = false,
  bool keep = false,
  bool keepLines = false,
  String align = 'left',
  int before = 0,
  int after = 120,
  bool border = false,
}) =>
    '<w:p><w:pPr>${style == null ? '' : '<w:pStyle w:val="$style"/>'}'
    '${keep ? '<w:keepNext/>' : ''}${keepLines ? '<w:keepLines/>' : ''}'
    '${border ? '<w:pBdr><w:top w:val="single" w:sz="6" w:space="8" w:color="$_rule"/></w:pBdr>' : ''}${rtl ? '<w:bidi/>' : ''}'
    '<w:spacing w:before="$before" w:after="$after" w:line="276" w:lineRule="auto"/>'
    '<w:jc w:val="${rtl && align == 'left' ? 'start' : align}"/></w:pPr>$runs</w:p>';

String _p(
  String text, {
  int size = 22,
  bool bold = false,
  bool rtl = false,
  bool keep = false,
  int before = 0,
  int after = 120,
  String color = _ink,
  String align = 'left',
  String? style,
  bool border = false,
}) => _paragraph(
  _run(text, size: size, bold: bold, rtl: rtl, color: color),
  style: style,
  rtl: rtl,
  keep: keep,
  before: before,
  after: after,
  align: align,
  border: border,
);

String _link(String name, String text, {int size = 21}) =>
    '<w:hyperlink w:anchor="$name" w:history="1">${_run(text, size: size, color: _blue, underline: true)}</w:hyperlink>';

String _plural(int count, String noun, [String? plural]) =>
    '$count ${count == 1 ? noun : plural ?? '${noun}s'}';

// The index uses an explicitly shortened excerpt. The detail section always
// contains the complete original note, including line breaks and script order.
String _excerpt(String note) {
  final text = note.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return 'Photographic record; no written note.';
  const limit = 120;
  if (text.runes.length <= limit) return text;
  final prefix = String.fromCharCodes(text.runes.take(limit));
  final space = prefix.lastIndexOf(' ');
  return '${space >= 80 ? prefix.substring(0, space) : prefix}…';
}

// This compact table style is used for the printable index, not decorative UI.
String _table(List<int> columns, List<String> rows, {bool rules = true}) =>
    '<w:tbl><w:tblPr><w:tblW w:w="5000" w:type="pct"/>'
    '<w:tblBorders>${rules ? '<w:bottom w:val="single" w:sz="6" w:color="$_rule"/><w:insideH w:val="single" w:sz="4" w:color="$_rule"/>' : '<w:bottom w:val="nil"/><w:insideH w:val="nil"/>'}</w:tblBorders>'
    '<w:tblCellMar><w:top w:w="80" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/><w:left w:w="0" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar>'
    '</w:tblPr><w:tblGrid>${columns.map((n) => '<w:gridCol w:w="$n"/>').join()}</w:tblGrid>${rows.join()}</w:tbl>';

String _row(List<String> cells, {bool header = false}) =>
    '<w:tr>${header ? '<w:trPr><w:tblHeader/></w:trPr>' : ''}${cells.map((p) => '<w:tc><w:tcPr><w:vAlign w:val="center"/></w:tcPr>$p</w:tc>').join()}</w:tr>';

String _runningLine(String left, String right) => _table(
  [4500, 4500],
  [
    _row([
      _paragraph(left, after: 0),
      _paragraph(right, align: 'right', after: 0),
    ]),
  ],
);

const _styles =
    '$_xml<w:styles xmlns:w="$_w">'
    '<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/><w:sz w:val="22"/><w:color w:val="$_ink"/></w:rPr></w:rPrDefault></w:docDefaults>'
    '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>'
    '<w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:qFormat/></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="0"/></w:pPr></w:style>'
    '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="1"/></w:pPr></w:style>'
    '</w:styles>';

Uint8List writeReportWord(ReportSnapshot report, ReportPaper paper) {
  final zip = Archive();
  void textFile(String path, String content) =>
      zip.addFile(ArchiveFile.bytes(path, utf8.encode(content)));
  final rels = StringBuffer(), body = StringBuffer();
  var imageId = 0, bookmark = 0;
  final paperWidth = paper == ReportPaper.a4 ? 11906 : 12240;
  final paperHeight = paper == ReportPaper.a4 ? 16838 : 15840;
  int pageWidth(bool landscape) => landscape ? paperHeight : paperWidth;
  int pageHeight(bool landscape) => landscape ? paperWidth : paperHeight;
  String section(bool landscape) =>
      '<w:sectPr><w:headerReference w:type="default" r:id="header"/>'
      '<w:footerReference w:type="default" r:id="footer"/><w:type w:val="nextPage"/>'
      '<w:pgSz w:w="${pageWidth(landscape)}" w:h="${pageHeight(landscape)}"${landscape ? ' w:orient="landscape"' : ''}/>'
      '<w:pgMar w:top="920" w:right="$_margin" w:bottom="900" w:left="$_margin" w:header="320" w:footer="320" w:gutter="0"/>'
      '</w:sectPr>';
  String sectionEnd(bool landscape) =>
      '<w:p><w:pPr><w:spacing w:after="0"/><w:rPr><w:sz w:val="2"/></w:rPr>${section(landscape)}</w:pPr></w:p>';
  String anchor(String name, String text, int size, {bool rule = false}) {
    final id = ++bookmark;
    return _paragraph(
      '<w:bookmarkStart w:id="$id" w:name="$name"/>'
      '${_run(text, size: size, bold: true)}<w:bookmarkEnd w:id="$id"/>',
      style: 'Heading1',
      keep: true,
      before: rule ? 180 : 0,
      after: 85,
      border: rule,
    );
  }

  String picture(
    ReportRaster item,
    String label,
    double maxWidthPt,
    double maxHeightPt,
  ) {
    final id = ++imageId;
    final scale = math.min(
      maxWidthPt * 12700 / item.width,
      maxHeightPt * 12700 / item.height,
    );
    final cx = (item.width * scale).round(), cy = (item.height * scale).round();
    final name = 'image$id.jpg';
    zip.addFile(ArchiveFile.bytes('word/media/$name', item.jpeg));
    rels.write(
      '<Relationship Id="img$id" Type="$_rel/image" Target="media/$name"/>',
    );
    final drawing =
        '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$id" name="$label" descr="$label"/>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic><pic:nvPicPr><pic:cNvPr id="$id" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="img$id"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
        '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
    return _paragraph(drawing, align: 'center', keepLines: true, after: 130);
  }

  String pointLinks(Iterable<ReportFinding> findings) => findings
      .map((f) => _link('Pin${f.number}', 'Pin ${f.number}'))
      .join(_run('  ·  ', size: 19, color: _muted));

  final photos = report.findings.fold(0, (count, f) => count + f.photos.length);
  final indexRows = <String>[
    _row([
      for (final label in ['Marked drawing', 'Observations', 'Photos'])
        _p(label, size: 19, bold: true, after: 0, color: _muted),
    ], header: true),
  ];
  for (final sheet in report.sheets) {
    final findings = report.findings
        .where((f) => f.page == sheet.page)
        .toList();
    indexRows.add(
      _row([
        _paragraph(
          _link('Sheet${sheet.page}', 'Drawing page ${sheet.page}'),
          after: 0,
        ),
        _paragraph(pointLinks(findings), after: 0),
        _p(
          '${findings.fold(0, (count, f) => count + f.photos.length)}',
          size: 21,
          after: 0,
        ),
      ]),
    );
  }
  final registerRows = <String>[
    _row([
      for (final label in ['Pin', 'Drawing', 'Observation excerpt', 'Photos'])
        _p(label, size: 19, bold: true, color: _muted, after: 0),
    ], header: true),
  ];
  for (final finding in report.findings) {
    final excerpt = _excerpt(finding.note);
    registerRows.add(
      _row([
        _paragraph(
          _link('Pin${finding.number}', 'Pin ${finding.number}'),
          after: 0,
        ),
        _paragraph(
          _link('Sheet${finding.page}', 'Page ${finding.page}'),
          after: 0,
        ),
        _p(excerpt, size: 21, rtl: rightToLeft(excerpt), after: 0),
        _p('${finding.photos.length}', size: 21, after: 0),
      ]),
    );
  }
  body
    ..write(
      _p(
        'Inspection record',
        size: 56,
        bold: true,
        style: 'Title',
        before: 300,
        after: 100,
      ),
    )
    ..write(
      _p(
        report.drawing,
        size: 34,
        rtl: rightToLeft(report.drawing),
        color: _blue,
        keep: true,
        after: 260,
      ),
    )
    ..write(
      _p('Prepared ${report.date} UTC', size: 21, color: _muted, after: 120),
    )
    ..write(
      _p(
        '${_plural(report.sheets.length, 'marked sheet')}  ·  ${_plural(report.findings.length, 'observation')}  ·  ${_plural(photos, 'photo')}',
        size: 25,
        bold: true,
        after: 280,
      ),
    )
    ..write(_p(report.introduction, after: 300))
    ..write(
      _p(
        'Drawing index',
        size: 31,
        bold: true,
        style: 'Heading2',
        keep: true,
        after: 80,
      ),
    )
    ..write(_table([3400, 5700, 1100], indexRows))
    ..write(
      _p(
        'Observation register',
        size: 31,
        bold: true,
        style: 'Heading2',
        keep: true,
        before: 240,
        after: 80,
      ),
    )
    ..write(_table([1100, 1500, 6500, 1100], registerRows))
    ..write(sectionEnd(false));

  for (final sheet in report.sheets) {
    final landscape = sheet.marked.width > sheet.marked.height;
    final contentWidth = (pageWidth(landscape) - 2 * _margin) / 20;
    final contentHeight = (pageHeight(landscape) - 920 - 900) / 20;
    final findings = report.findings
        .where((f) => f.page == sheet.page)
        .toList();
    body
      ..write(anchor('Sheet${sheet.page}', 'Drawing page ${sheet.page}', 38))
      ..write(
        _p(
          _plural(findings.length, 'observation'),
          size: 21,
          color: _muted,
          keep: true,
          after: 80,
        ),
      )
      ..write(
        picture(
          sheet.marked,
          'Drawing page ${sheet.page}',
          contentWidth,
          contentHeight - 96,
        ),
      )
      ..write(_paragraph(pointLinks(findings), after: 0))
      ..write(sectionEnd(landscape));
  }

  final detailWidth = (paperWidth - 2 * _margin) / 20;
  for (final pin in report.findings) {
    final note = pin.note.trim().isEmpty
        ? 'Photographic record; no written note.'
        : pin.note;
    final compactNote = note.length <= 260 && '\n'.allMatches(note).length <= 5;
    body
      ..write(anchor('Pin${pin.number}', 'Pin ${pin.number}', 36, rule: true))
      ..write(
        _paragraph(
          _link('Sheet${pin.page}', 'Back to drawing page ${pin.page}'),
          keep: true,
          after: 100,
        ),
      )
      ..write(
        _p(
          note,
          size: 23,
          rtl: rightToLeft(note),
          keep: compactNote,
          after: 150,
        ),
      )
      ..write(
        _p(
          'Location on drawing page ${pin.page}',
          size: 21,
          bold: true,
          color: _muted,
          keep: true,
          align: 'center',
          after: 55,
        ),
      )
      ..write(
        picture(
          pin.crop,
          'Location of pin ${pin.number}',
          math.min(detailWidth, 320),
          180,
        ),
      );
    for (var i = 0; i < pin.photos.length; i++) {
      final caption = photoLabel(pin.number, i);
      body
        ..write(
          _p(
            caption,
            size: 22,
            bold: true,
            color: _muted,
            keep: true,
            align: 'center',
            before: 80,
            after: 65,
          ),
        )
        ..write(picture(pin.photos[i], caption, detailWidth, 250));
    }
  }

  textFile(
    '[Content_Types].xml',
    '$_xml<Types xmlns="$_types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/><Default Extension="jpg" ContentType="image/jpeg"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/header.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>'
        '<Override PartName="/word/footer.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>',
  );
  textFile(
    '_rels/.rels',
    '$_xml<Relationships xmlns="$_rels"><Relationship Id="document" Type="$_rel/officeDocument" Target="word/document.xml"/></Relationships>',
  );
  textFile(
    'word/_rels/document.xml.rels',
    '$_xml<Relationships xmlns="$_rels">$rels'
        '<Relationship Id="header" Type="$_rel/header" Target="header.xml"/><Relationship Id="footer" Type="$_rel/footer" Target="footer.xml"/>'
        '<Relationship Id="styles" Type="$_rel/styles" Target="styles.xml"/></Relationships>',
  );
  textFile('word/styles.xml', _styles);
  textFile(
    'word/header.xml',
    '$_xml<w:hdr xmlns:w="$_w">${_runningLine(_run('STRUCTURAL INSPECTION', size: 19, bold: true), _run('DRAFT / FOR REVIEW', size: 19, bold: true, color: _blue))}</w:hdr>',
  );
  textFile(
    'word/footer.xml',
    '$_xml<w:ftr xmlns:w="$_w">${_runningLine(_run('Inspector Assistant · Draft for review', size: 18, color: _muted), '${_run('Page ', size: 18, color: _muted)}<w:fldSimple w:instr="PAGE">${_run('1', size: 18, color: _muted)}</w:fldSimple>')}</w:ftr>',
  );
  textFile(
    'word/document.xml',
    '$_xml<w:document xmlns:w="$_w" xmlns:r="$_rel" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<w:body>$body${section(false)}</w:body></w:document>',
  );
  return ZipEncoder().encodeBytes(zip);
}
