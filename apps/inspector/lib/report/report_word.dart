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

String _p(
  String text, {
  int size = 22,
  bool bold = false,
  bool rtl = false,
  bool keep = false,
}) {
  final parts = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  final body = parts
      .map((s) => '<w:t xml:space="preserve">${_escape(s)}</w:t>')
      .join('<w:br/>');
  return '<w:p><w:pPr>${rtl ? "<w:bidi/>" : ""}${keep ? "<w:keepNext/>" : ""}'
      '<w:spacing w:after="110"/></w:pPr><w:r><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/>'
      '${bold ? "<w:b/>" : ""}${rtl ? "<w:rtl/>" : ""}<w:sz w:val="$size"/><w:szCs w:val="$size"/>'
      '</w:rPr>$body</w:r></w:p>';
}

const _break = '<w:p><w:r><w:br w:type="page"/></w:r></w:p>';

Uint8List writeReportWord(ReportSnapshot report, ReportPaper paper) {
  final zip = Archive();
  void textFile(String path, String content) =>
      zip.addFile(ArchiveFile.bytes(path, utf8.encode(content)));
  final rels = StringBuffer(), body = StringBuffer();
  var imageId = 0, bookmark = 0;
  final width = paper == ReportPaper.a4 ? 11906 : 12240;
  final height = paper == ReportPaper.a4 ? 16838 : 15840;
  String anchor(String name, String text, int size) {
    final id = ++bookmark;
    return '<w:bookmarkStart w:id="$id" w:name="$name"/>${_p(text, size: size, bold: true, keep: true)}<w:bookmarkEnd w:id="$id"/>';
  }

  String link(String name, String label) =>
      '<w:p><w:hyperlink w:anchor="$name"><w:r><w:rPr><w:color w:val="204D86"/><w:u w:val="single"/></w:rPr><w:t>${_escape(label)}</w:t></w:r></w:hyperlink></w:p>';
  String picture(ReportRaster item, String label, double maxInchesHigh) {
    final id = ++imageId;
    final cxLimit = (width - 1920) * 635;
    final scale = math.min(
      cxLimit / item.width,
      maxInchesHigh * 914400 / item.height,
    );
    final cx = (item.width * scale).round(), cy = (item.height * scale).round();
    final name = 'image$id.jpg';
    zip.addFile(ArchiveFile.bytes('word/media/$name', item.jpeg));
    rels.write(
      '<Relationship Id="img$id" Type="$_rel/image" Target="media/$name"/>',
    );
    return '<w:p><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$id" name="$label" descr="$label"/>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic><pic:nvPicPr><pic:cNvPr id="$id" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="img$id"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
        '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>';
  }

  body
    ..write(_p('STRUCTURAL INSPECTION  /  DRAFT FOR REVIEW', size: 19))
    ..write(_p('Inspection record', size: 42, bold: true))
    ..write(_p(report.drawing, size: 28, rtl: rightToLeft(report.drawing)))
    ..write(
      _p(
        'Prepared ${report.date} UTC   |   ${report.findings.length} observations',
        size: 20,
      ),
    )
    ..write(_p(report.introduction));
  for (final s in report.sheets) {
    body
      ..write(_break)
      ..write(anchor('Sheet${s.page}', 'Drawing page ${s.page}', 31))
      ..write(picture(s.marked, 'Drawing page ${s.page}', 5.8));
    for (final p in report.findings.where((p) => p.page == s.page)) {
      body.write(link('Pin${p.number}', 'Pin ${p.number}'));
    }
  }
  for (final p in report.findings) {
    body
      ..write(_break)
      ..write(anchor('Pin${p.number}', 'Pin ${p.number}', 31))
      ..write(link('Sheet${p.page}', 'Back to drawing page ${p.page}'))
      ..write(
        _p(
          p.note.trim().isEmpty
              ? 'Photographic record; no written note.'
              : p.note,
          rtl: rightToLeft(p.note),
        ),
      )
      ..write(_p('Location on drawing page ${p.page}', size: 19, keep: true))
      ..write(picture(p.crop, 'Location of pin ${p.number}', 1.6));
    for (var i = 0; i < p.photos.length; i++) {
      final caption = photoLabel(p.number, i);
      body
        ..write(_p(caption, size: 19, bold: true, keep: true))
        ..write(picture(p.photos[i], caption, 2.8));
    }
  }
  textFile(
    '[Content_Types].xml',
    '$_xml<Types xmlns="$_types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/><Default Extension="jpg" ContentType="image/jpeg"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/footer.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/></Types>',
  );
  textFile(
    '_rels/.rels',
    '$_xml<Relationships xmlns="$_rels"><Relationship Id="document" Type="$_rel/officeDocument" Target="word/document.xml"/></Relationships>',
  );
  textFile(
    'word/_rels/document.xml.rels',
    '$_xml<Relationships xmlns="$_rels">$rels<Relationship Id="footer" Type="$_rel/footer" Target="footer.xml"/></Relationships>',
  );
  textFile(
    'word/footer.xml',
    '$_xml<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">${_p("Structural inspection  /  Draft for review", size: 17)}</w:ftr>',
  );
  textFile(
    'word/document.xml',
    '$_xml<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="$_rel" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<w:body>$body<w:sectPr><w:footerReference w:type="default" r:id="footer"/><w:pgSz w:w="$width" w:h="$height"/>'
        '<w:pgMar w:top="960" w:right="960" w:bottom="1080" w:left="960" w:header="480" w:footer="480" w:gutter="0"/></w:sectPr></w:body></w:document>',
  );
  return ZipEncoder().encodeBytes(zip);
}
