import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../local_files_stub.dart'
    if (dart.library.js_interop) '../local_files_web.dart';
import '../store.dart';
import 'report_data.dart';
import 'report_pdf.dart';
import 'report_snapshot.dart';
import 'report_word.dart';

enum ReportFileFormat {
  pdf('PDF', 'Fixed layout', 'pdf', MimeType.pdf),
  word('Editable Word', '.docx', 'docx', MimeType.microsoftWord);

  const ReportFileFormat(
    this.label,
    this.description,
    this.extension,
    this.mime,
  );
  final String label;
  final String description;
  final String extension;
  final MimeType mime;
}

typedef PreparedDraft = ({
  Uint8List bytes,
  int markedSheets,
  int observations,
  int photos,
});

Future<void> showInspectionReport(
  BuildContext context, {
  required SiteStore store,
  required Drawing drawing,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => ReportExportDialog(
    drawingName: drawing.name,
    prepareFile: (format, paper, onProgress) async {
      final report = await readInspectionReport(
        store,
        drawing,
        onRasterProgress: onProgress,
      );
      final bytes = format == ReportFileFormat.pdf
          ? await writeReportPdf(
              report,
              paper,
              await rootBundle.load('assets/report/DejaVuSans.ttf'),
            )
          : writeReportWord(report, paper);
      return (
        bytes: bytes,
        markedSheets: report.sheets.length,
        observations: report.findings.length,
        photos: report.findings.fold<int>(0, (n, pin) => n + pin.photos.length),
      );
    },
    saveFile: (format, bytes) async {
      // The second, explicit user gesture opens the native picker / browser download.
      final name =
          'inspection-draft-${DateTime.now().toUtc().millisecondsSinceEpoch}';
      if (kIsWeb) {
        requestBrowserDownload(
          '$name.${format.extension}',
          format.mime.type,
          bytes,
        );
        return true;
      }
      return await FileSaver.instance.saveAs(
            name: name,
            bytes: bytes,
            fileExtension: format.extension,
            mimeType: format.mime,
          ) !=
          null;
    },
  ),
);

/// Separates file I/O from the dialog, so cancellation, failures and re-entry
/// can be exercised without invoking a platform file picker.
class ReportExportDialog extends StatefulWidget {
  const ReportExportDialog({
    super.key,
    required this.drawingName,
    required this.prepareFile,
    required this.saveFile,
  });

  final String drawingName;
  final Future<PreparedDraft> Function(
    ReportFileFormat,
    ReportPaper,
    void Function(int done, int total),
  )
  prepareFile;
  final Future<bool> Function(ReportFileFormat, Uint8List) saveFile;

  @override
  State<ReportExportDialog> createState() => _ReportExportDialogState();
}

enum _Job { idle, preparing, saving }

class _ReportExportDialogState extends State<ReportExportDialog> {
  var _format = ReportFileFormat.pdf;
  var _paper = ReportPaper.a4;
  var _job = _Job.idle;
  var _progressStep = 0;
  var _showOptions = true;
  PreparedDraft? _prepared;
  String? _error;
  String? _notice;

  bool get _busy => _job != _Job.idle;
  String get _extension => _format.extension.toUpperCase();
  String get _paperName => _paper == ReportPaper.a4 ? 'A4' : 'US Letter';

  void _select({ReportFileFormat? format, ReportPaper? paper}) {
    if (_busy ||
        (format ?? _format) == _format && (paper ?? _paper) == _paper) {
      return;
    }
    setState(() {
      _format = format ?? _format;
      _paper = paper ?? _paper;
      // A report generated with old settings must never be downloaded as another format.
      _prepared = null;
      _error = null;
      _notice = null;
    });
  }

  Future<void> _prepare() async {
    if (_busy) return;
    if (_prepared != null) {
      setState(() => _showOptions = false);
      return;
    }
    setState(() {
      _job = _Job.preparing;
      _progressStep = 0;
      _error = null;
      _notice = null;
    });
    try {
      final file = await widget.prepareFile(_format, _paper, (done, total) {
        // Redraw at most twenty times while encoding the report's images.
        if (!mounted || _job != _Job.preparing || total <= 0) return;
        final next = ((done * 20) ~/ total).clamp(0, 20);
        if (next != _progressStep) setState(() => _progressStep = next);
      });
      if (file.bytes.isEmpty) {
        throw const FormatException(
          'The report is empty. Check the drawing and try again.',
        );
      }
      if (mounted) {
        setState(() {
          _prepared = file;
          _showOptions = false;
        });
      }
    } on FormatException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.message.isEmpty
              ? 'A file could not be read. Check the drawing and photos, then retry.'
              : e.message,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not prepare the report. Check that the drawing and its photos open on this device. Your inspection has not changed.',
        );
      }
    } finally {
      if (mounted) setState(() => _job = _Job.idle);
    }
  }

  Future<void> _save() async {
    final file = _prepared;
    if (_busy || file == null) return;
    setState(() {
      _job = _Job.saving;
      _error = null;
      _notice = null;
    });
    try {
      final accepted = await widget.saveFile(_format, file.bytes);
      if (!mounted) return;
      if (!accepted) {
        setState(
          () => _notice = 'Nothing was saved. The draft is still ready.',
        );
        return;
      }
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
          () => _error =
              'Could not save the file. Check available space, then try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _job = _Job.idle);
    }
  }

  Widget _formatChoices(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return RadioGroup<ReportFileFormat>(
      groupValue: _format,
      onChanged: (value) {
        if (value != null) _select(format: value);
      },
      child: LayoutBuilder(
        builder: (context, box) {
          // The auxiliary description must still fit beside a radio and its label.
          final sideBySide =
              box.maxWidth >= 344 &&
              (MediaQuery.textScalerOf(context).scale(16) <= 19);
          Widget choice(ReportFileFormat value) {
            final selected = _format == value;
            return Material(
              color: selected ? colors.primaryContainer : colors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(
                  color: selected ? colors.primary : colors.outlineVariant,
                  width: selected ? 1.5 : 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: RadioListTile<ReportFileFormat>(
                value: value,
                enabled: !_busy,
                contentPadding: const EdgeInsetsDirectional.fromSTEB(
                  4,
                  2,
                  10,
                  2,
                ),
                horizontalTitleGap: 2,
                title: Text(
                  value.label,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? colors.onPrimaryContainer
                        : colors.onSurface,
                  ),
                ),
                subtitle: Text(
                  value.description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            );
          }

          if (sideBySide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: choice(ReportFileFormat.pdf)),
                const SizedBox(width: 8),
                Expanded(child: choice(ReportFileFormat.word)),
              ],
            );
          }
          return Column(
            children: [
              choice(ReportFileFormat.pdf),
              const SizedBox(height: 8),
              choice(ReportFileFormat.word),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _options(BuildContext context) {
    final theme = Theme.of(context);
    final heading = theme.textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
    );
    return [
      Text('File format', style: heading),
      const SizedBox(height: 8),
      _formatChoices(context),
      const SizedBox(height: 16),
      Text('Paper size', style: heading),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        runSpacing: 2,
        children: [
          for (final size in ReportPaper.values)
            ChoiceChip(
              label: Text(size == ReportPaper.a4 ? 'A4' : 'US Letter'),
              showCheckmark: true,
              selected: _paper == size,
              onSelected: _busy ? null : (_) => _select(paper: size),
            ),
        ],
      ),
      const SizedBox(height: 12),
      Text(
        'Exports marked sheets, notes and photos. To restore a draft later, use Back up inspection (.iab) instead.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ];
  }

  Widget _receipt(BuildContext context, PreparedDraft file) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    String count(int n, String item) => '$n $item${n == 1 ? '' : 's'}';
    final size = file.bytes.length < 1024 * 1024
        ? '${(file.bytes.length / 1024).ceil()} KiB'
        : '${(file.bytes.length / (1024 * 1024)).toStringAsFixed(1)} MiB';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Material(
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: colors.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.task_alt, color: colors.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Draft ready to save',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 16,
                    runSpacing: 4,
                    children: [
                      for (final value in [_extension, _paperName, size])
                        Text(value, style: theme.textTheme.labelLarge),
                    ],
                  ),
                  const Divider(height: 24),
                  Wrap(
                    spacing: 16,
                    runSpacing: 4,
                    children: [
                      for (final value in [
                        count(file.markedSheets, 'marked sheet'),
                        count(file.observations, 'observation'),
                        count(file.photos, 'photo'),
                      ])
                        Text(value, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _showOptions = true;
                  _notice = null;
                  _error = null;
                }),
          child: const Text('Change options'),
        ),
        Text(
          'Review the numbered sheets, notes and photos before sharing.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _progress(BuildContext context) {
    final encoding = _job == _Job.preparing;
    final writing = encoding && _progressStep == 20;
    final label = !encoding
        ? 'Opening save destination…'
        : writing
        ? 'Writing $_extension…'
        : 'Preparing drawings and photos…';
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          if (encoding && !writing) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _progressStep / 20,
              semanticsLabel: 'Preparing report images',
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final inset = compact ? 16.0 : 24.0;
    final prepared = _prepared;
    final options = _showOptions || prepared == null;
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        insetPadding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 32,
          vertical: compact ? 12 : 24,
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 496),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  // New phases begin at their heading, including an error reached
                  // after selecting the last option on a short viewport.
                  key: ValueKey((
                    _job,
                    options,
                    _error != null,
                    _notice != null,
                  )),
                  primary: false,
                  padding: EdgeInsets.fromLTRB(inset, inset, inset, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        header: true,
                        namesRoute: true,
                        child: Text(
                          'Export inspection',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Tooltip(
                        message: widget.drawingName,
                        excludeFromSemantics: true,
                        child: Text(
                          widget.drawingName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const Divider(height: 24),
                      if (_error case final error?) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            error,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.error,
                            ),
                          ),
                        ),
                      ],
                      if (_notice case final notice?) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            notice,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                      if (_error != null || _notice != null)
                        const SizedBox(height: 12),
                      if (_busy) _progress(context),
                      if (_job != _Job.preparing) ...[
                        if (_busy) const SizedBox(height: 12),
                        if (options)
                          ..._options(context)
                        else
                          _receipt(context, prepared),
                      ],
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: colors.outlineVariant),
              Padding(
                padding: EdgeInsets.fromLTRB(inset, 8, inset, 10),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  overflowSpacing: 4,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      child: const Text('Close'),
                    ),
                    FilledButton(
                      key: const ValueKey('report-primary'),
                      onPressed: _busy
                          ? null
                          : options
                          ? _prepare
                          : _save,
                      child: Text(
                        options
                            ? (_prepared == null
                                  ? 'Prepare draft'
                                  : 'Review draft')
                            : 'Save $_extension',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
