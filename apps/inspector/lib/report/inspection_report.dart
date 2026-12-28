import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../store.dart';
import 'report_data.dart';
import 'report_pdf.dart';
import 'report_snapshot.dart';
import 'report_word.dart';

Future<void> showInspectionReport(
  BuildContext context, {
  required SiteStore store,
  required Drawing drawing,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _ReportDialog(store: store, drawing: drawing),
);

class _ReportDialog extends StatefulWidget {
  const _ReportDialog({required this.store, required this.drawing});
  final SiteStore store;
  final Drawing drawing;
  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

enum _Format { pdf, word }

class _ReportDialogState extends State<_ReportDialog> {
  var format = _Format.pdf;
  var paper = ReportPaper.a4;
  var busy = false;
  var progressStep = 0;
  Uint8List? bytes;
  String? error;
  String? summary;
  String get extension => format == _Format.pdf ? 'pdf' : 'docx';

  Future<void> prepare() async {
    setState(() {
      busy = true;
      error = null;
      summary = null;
      progressStep = 0;
    });
    try {
      final report = await readInspectionReport(
        widget.store,
        widget.drawing,
        onRasterProgress: (done, total) {
          // At most 20 redraws. An indeterminate animation would repaint the
          // entire canvas while the browser is decoding the engineer's photos.
          final next = (done * 20) ~/ total;
          if (mounted && next != progressStep) {
            setState(() => progressStep = next);
          }
        },
      );
      final result = format == _Format.pdf
          ? await writeReportPdf(
              report,
              paper,
              await rootBundle.load('assets/report/DejaVuSans.ttf'),
            )
          : writeReportWord(report, paper);
      if (!mounted) return;
      final count = report.findings.fold(0, (n, p) => n + p.photos.length);
      setState(() {
        bytes = result;
        summary =
            '${report.findings.length} ${report.findings.length == 1 ? 'pin' : 'pins'} · $count ${count == 1 ? 'photo' : 'photos'} · ${(result.length / 1024).ceil()} KB';
      });
    } on FormatException catch (e) {
      if (mounted) {
        setState(
          () => error = e.message.isEmpty
              ? 'A file could not be read. Nothing was saved.'
              : e.message,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'The report could not be prepared. Check that the drawing and its photos open on this device. Your inspection has not changed.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      // A second, explicit tap starts the save picker on mobile and the browser.
      final name =
          'inspection-draft-${DateTime.now().toUtc().millisecondsSinceEpoch}';
      final result = await FileSaver.instance.saveAs(
        name: name,
        bytes: bytes!,
        fileExtension: extension,
        mimeType: format == _Format.pdf ? MimeType.pdf : MimeType.microsoftWord,
      );
      if (!mounted || result == null) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            kIsWeb ? 'Report download requested.' : 'Draft report saved.',
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'Could not save the file. Check available space, then try again.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = bytes != null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: const Text('Export inspection'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.drawing.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Creates a draft on this device. Review the numbered plans, notes and photographs before sharing.',
                ),
                const SizedBox(height: 16),
                const Text(
                  'Format',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final f in _Format.values)
                      ChoiceChip(
                        label: Text(f == _Format.pdf ? 'PDF' : 'Editable Word'),
                        selected: format == f,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                format = f;
                                bytes = null;
                                error = null;
                                summary = null;
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  'Paper',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final s in ReportPaper.values)
                      ChoiceChip(
                        label: Text(s == ReportPaper.a4 ? 'A4' : 'Letter'),
                        selected: paper == s,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                paper = s;
                                bytes = null;
                                error = null;
                                summary = null;
                              }),
                      ),
                  ],
                ),
                if (busy)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ready
                              ? 'Saving report…'
                              : progressStep == 20
                              ? 'Writing ${extension.toUpperCase()}…'
                              : 'Preparing drawings and photos…',
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: ready ? 1 : progressStep / 20,
                          semanticsLabel: 'Preparing report',
                        ),
                      ],
                    ),
                  ),
                if (summary != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(liveRegion: true, child: Text(summary!)),
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: busy ? null : (ready ? save : prepare),
            child: Text(
              ready ? 'Save ${extension.toUpperCase()}' : 'Prepare draft',
            ),
          ),
        ],
      ),
    );
  }
}
