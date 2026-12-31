import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import 'field_file_limits.dart';
import 'report/report_photo.dart' show checkWebPhotoHeader;
import 'store.dart';

part 'editor_photos.dart';

class NoteEditor extends StatefulWidget {
  const NoteEditor({
    super.key,
    required this.store,
    required this.drawing,
    required this.pin,
    required this.recent,
    this.pickPhoto,
    this.onSaved,
  });
  final SiteStore store;
  final String drawing;
  final Pin pin;
  final List<String> recent;
  final Future<XFile?> Function(ImageSource)? pickPhoto;
  final VoidCallback? onSaved;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> {
  late final text = TextEditingController(text: widget.pin.note);
  final _noteFieldKey = GlobalKey();
  final _noteFocus = FocusNode(debugLabel: 'Observation note');
  final photos = <Photo>[];
  Future<void> writes = Future.value();
  int revision = 0, persistedRevision = 0;
  int? _loadedRev;
  bool opening = true, busy = true, failed = false, showRecent = false;
  late bool hasSaved = widget.pin.note.isNotEmpty;
  late String lastDurableNote = widget.pin.note;
  bool saveFailed = false;
  String? actionError;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final existing = await widget.store.photos(widget.pin.id);
      _loadedRev = await widget.store.pinRevision(widget.pin.id);
      if (!mounted) return;
      photos.addAll(existing);
      hasSaved = hasSaved || existing.isNotEmpty;
    } catch (_) {
      failed = true;
    }
    if (mounted) {
      setState(() {
        opening = false;
        busy = false;
      });
    }
  }

  @override
  void dispose() {
    _noteFocus.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> _persistDraft(String note, {bool awaitingCamera = false}) async {
    try {
      await widget.store.saveEditorDraft(
        drawing: widget.drawing,
        pin: widget.pin,
        note: note,
        awaitingCamera: awaitingCamera,
      );
    } catch (_) {
      // Draft persistence is best-effort and must never mask primary saves.
    }
  }

  Future<void> save(String note) {
    final current = ++revision;
    setState(() {
      saveFailed = false;
      actionError = null;
    });
    // An empty editor is not evidence. Keep the last durable note until
    // the engineer confirms removal, even if the app is killed right now.
    if (note.trim().isEmpty && photos.isEmpty) return writes;
    writes = writes.then((_) async {
      await _persistDraft(note);
      try {
        await widget.store.save(
          widget.drawing,
          widget.pin,
          note,
          expectedRev: _loadedRev,
        );
        _loadedRev = (_loadedRev ?? 0) + 1;
        widget.onSaved?.call();
        if (!mounted) return;
        setState(() {
          hasSaved = true;
          lastDurableNote = note;
          persistedRevision = current;
          if (revision == current) saveFailed = false;
        });
      } on ConcurrentEditException {
        if (mounted && revision == current) {
          setState(() {
            saveFailed = true;
            actionError = 'This observation was changed in another tab. Close and reopen to review before overwriting.';
          });
        }
      } catch (_) {
        if (mounted && revision == current) setState(() => saveFailed = true);
      }
    });
    return writes;
  }

  Future<void> action(Future<void> Function() change) async {
    if (busy) return;
    setState(() {
      busy = true;
      actionError = null;
    });
    try {
      await change();
    } on FieldFileTooLarge catch (error) {
      actionError = error.message;
    } on PlatformException catch (e) {
      final code = e.code.toLowerCase();
      if (code.contains('denied') || code.contains('permission')) {
        actionError = 'Camera or photo access was denied. Enable permission in Settings, or choose an existing photo.';
      } else {
        actionError = 'Could not access the camera or photo library. You can retry or keep editing your note.';
      }
    } catch (_) {
      actionError =
          'Change not saved. Check permissions and device storage, then retry.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void savedWithPhotoChange() {
    hasSaved = true;
    lastDurableNote = text.text;
    persistedRevision = revision;
    saveFailed = false;
    _loadedRev = (_loadedRev ?? 0) + 1;
    widget.onSaved?.call();
  }

  Future<void> attach(ImageSource source) => action(() async {
    // Persist the editor draft BEFORE opening Android's camera activity so
    // process death cannot lose the note or target pin association.
    if (!kIsWeb) {
      await writes;
      await _persistDraft(
        text.text,
        awaitingCamera: source == ImageSource.camera,
      );
      if (!mounted) return;
    }
    // A web chooser must start inside the tap, not after a SQLite round trip.
    // Typed notes already enqueue draft writes; wait for them before committing.
    final file =
        await (widget.pickPhoto?.call(source) ??
            ImagePicker().pickImage(
              source: source,
              requestFullMetadata: false,
            ));
    if (!mounted) return;
    if (file == null) {
      if (!kIsWeb) await _persistDraft(text.text, awaitingCamera: false);
      return;
    }
    final bytes = kIsWeb
        ? await readWebFieldFile(
            kind: 'This photo',
            length: file.length,
            read: file.readAsBytes,
          )
        : await file.readAsBytes();
    if (!mounted) return;
    if (kIsWeb) {
      try {
        checkWebPhotoHeader(bytes);
      } on FormatException catch (error) {
        actionError = error.message;
        return;
      }
    }
    final photo = (id: const Uuid().v4(), bytes: bytes);
    await writes;
    if (!mounted) return;
    await widget.store.saveWithPhoto(
      widget.drawing,
      widget.pin,
      text.text,
      photo,
    );
    await _persistDraft(text.text, awaitingCamera: false);
    if (!mounted) return;
    photos.add(photo);
    savedWithPhotoChange();
  });

  Future<void> preview(int index) async {
    FocusScope.of(context).unfocus();
    final removal = await showDialog<int>(
      context: context,
      builder: (_) => _PhotoViewer(
        initialIndex: index,
        photos: List.unmodifiable(photos),
        pin: widget.pin,
      ),
    );
    if (removal != null && mounted) {
      await removePhoto(photos[removal], removal + 1);
    }
  }

  Future<void> removePhoto(Photo photo, int number) async {
    final lastEvidence = photos.length == 1 && text.text.trim().isEmpty;
    final question = lastEvidence
        ? 'Remove the only photo and its empty observation?'
        : 'Remove photo $number from this point?';
    if (!await confirm(question, 'Remove') || !mounted) return;
    if (lastEvidence) {
      await finish(delete: true);
    } else {
      await action(() async {
        await writes;
        await widget.store.saveAndDetach(
          widget.drawing,
          widget.pin,
          text.text,
          photo.id,
        );
        if (!mounted) return;
        photos.remove(photo);
        savedWithPhotoChange();
      });
    }
  }

  Future<void> finish({bool delete = false}) => action(() async {
    await writes;
    if (!mounted) return;
    final blank = text.text.trim().isEmpty && photos.isEmpty;
    if (delete || blank) {
      if (!hasSaved) {
        await widget.store.clearEditorDraft(widget.pin.id);
        if (mounted) Navigator.pop(context, 'discarded');
        return;
      }
      if (!delete &&
          !await confirm(
            'Remove this point and its last saved note?',
            'Remove',
          )) {
        if (!mounted) return;
        text.value = TextEditingValue(
          text: lastDurableNote,
          selection: TextSelection.collapsed(offset: lastDurableNote.length),
        );
        revision = persistedRevision;
        saveFailed = false;
        return;
      }
      await widget.store.remove(widget.pin.id);
      if (mounted) Navigator.pop(context, 'deleted');
      return;
    }
    if (!hasSaved || lastDurableNote != text.text.trim() || saveFailed) {
      await save(text.text.trim());
    }
    if (mounted && !saveFailed) {
      await widget.store.clearEditorDraft(widget.pin.id);
      if (mounted) Navigator.pop(context, 'saved');
    }
  });

  Future<bool> confirm(String question, String verb) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(question),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(verb),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (failed || opening) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Icon(
                failed ? Icons.error_outline : Icons.location_on_outlined,
                color: failed ? colors.error : colors.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  failed
                      ? 'Photos could not be loaded. Your draft was not changed.'
                      : 'Opening observation…',
                ),
              ),
              if (failed)
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close'),
                ),
            ],
          ),
        ),
      );
    }
    // Only create and autofocus the field once it really is editable. Some
    // platform IMEs cache the initial read-only input connection.
    final term = text.text.trim().toLowerCase();
    final suggestions = widget.recent
        .where((n) => n.toLowerCase().contains(term) && n.toLowerCase() != term)
        .take(3)
        .toList();
    final camera = [
      TargetPlatform.iOS,
      TargetPlatform.android,
    ].contains(defaultTargetPlatform);
    final blank = text.text.trim().isEmpty && photos.isEmpty;
    final saving = revision != persistedRevision && !blank;
    final error =
        actionError ??
        (saveFailed ? 'Not saved. Check device storage, then retry.' : null);
    final status =
        error ??
        (saving
            ? 'Saving on this device…'
            : blank && hasSaved
            ? 'Your last saved note is kept until you finish.'
            : hasSaved
            ? 'Saved on this device'
            : 'Add a note or photo to save this point.');

    final header = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 12, 12),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 44,
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.location_on_outlined,
              color: colors.onPrimaryContainer,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'Observation ${widget.pin.number}',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Page ${widget.pin.page}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (hasSaved)
            IconButton(
              tooltip: 'Delete observation',
              onPressed: busy
                  ? null
                  : () async {
                      if (await confirm(
                            'Delete this observation and its photos?',
                            'Delete',
                          ) &&
                          mounted) {
                        await finish(delete: true);
                      }
                    },
              icon: const Icon(Icons.delete_outline),
              color: colors.onSurfaceVariant,
            ),
        ],
      ),
    );
    final field = TextField(
      key: _noteFieldKey,
      focusNode: _noteFocus,
      controller: text,
      autofocus: true,
      readOnly: busy,
      minLines: 2,
      maxLines: 5,
      textCapitalization: TextCapitalization.sentences,
      decoration: const InputDecoration(
        labelText: 'Observation note',
        hintText: 'What did you observe?',
        alignLabelWithHint: true,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        border: OutlineInputBorder(),
      ),
      onChanged: save,
    );
    final form = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 20, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field,
          if (widget.recent.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: busy
                    ? null
                    : () => setState(() => showRecent = !showRecent),
                icon: Icon(
                  showRecent ? Icons.expand_less : Icons.history,
                  size: 18,
                ),
                label: const Text('Reuse a note'),
              ),
            ),
          if (showRecent && suggestions.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
              child: Text(
                'No matching notes from this drawing.',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          if (showRecent && suggestions.isNotEmpty)
            Material(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final (i, s) in suggestions.indexed) ...[
                    if (i > 0) const Divider(height: 1),
                    ListTile(
                      title: Text(
                        s,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.north_west, size: 17),
                      onTap: busy
                          ? null
                          : () {
                              text.value = TextEditingValue(
                                text: s,
                                selection: TextSelection.collapsed(
                                  offset: s.length,
                                ),
                              );
                              setState(() => showRecent = false);
                              _noteFocus.requestFocus();
                              save(s);
                            },
                    ),
                  ],
                ],
              ),
            ),
          SizedBox(height: widget.recent.isEmpty ? 16 : 8),
          _PhotoStrip(
            photos: photos,
            enabled: !busy,
            camera: camera,
            onAttach: attach,
            onPreview: preview,
          ),
        ],
      ),
    );
    final footer = _EditorFooter(
      status: status,
      hasError: error != null,
      saving: saving,
      saved: hasSaved && !blank,
      onRetry: saveFailed && !busy ? () => save(text.text) : null,
      onDone: busy ? null : () => finish(),
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
            finish(),
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
            finish(),
      },
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) finish();
        },
        child: Padding(
          // Dialog removes consumed insets; a modal bottom sheet does not.
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                // When the keyboard or very large text leaves too little room
                // to pin chrome, scroll the entire sheet rather than clipping
                // the field or making Done unreachable.
                final scrollAll =
                    !constraints.hasBoundedHeight ||
                    constraints.maxHeight < (scale > 1.4 ? 340 : 245);
                if (scrollAll) {
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        header,
                        const Divider(height: 1),
                        form,
                        const Divider(height: 1),
                        footer,
                      ],
                    ),
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    header,
                    const Divider(height: 1),
                    Flexible(
                      fit: FlexFit.loose,
                      child: SingleChildScrollView(child: form),
                    ),
                    const Divider(height: 1),
                    footer,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _EditorFooter extends StatelessWidget {
  const _EditorFooter({
    required this.status,
    required this.hasError,
    required this.saving,
    required this.saved,
    required this.onRetry,
    required this.onDone,
  });
  final String status;
  final bool hasError, saving, saved;
  final VoidCallback? onRetry, onDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = hasError
        ? colors.onErrorContainer
        : colors.onSurfaceVariant;
    final statusText = Semantics(
      liveRegion: hasError,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            hasError
                ? Icons.error_outline
                : saving
                ? Icons.schedule
                : saved
                ? Icons.check_circle_outline
                : Icons.edit_location_alt_outlined,
            color: hasError
                ? colors.error
                : saved && !saving
                ? colors.primary
                : foreground,
            size: 19,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              status,
              style: theme.textTheme.bodySmall?.copyWith(
                color: foreground,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
    final done = Tooltip(
      message:
          defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.iOS
          ? 'Finish (Command+Enter)'
          : 'Finish (Ctrl+Enter)',
      excludeFromSemantics: true,
      child: FilledButton(onPressed: onDone, child: const Text('Done')),
    );
    return ColoredBox(
      color: hasError ? colors.errorContainer : colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 8, 14, 8),
        child: LayoutBuilder(
          builder: (context, c) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            if (hasError || c.maxWidth < 210 * scale) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  statusText,
                  const SizedBox(height: 4),
                  Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      if (onRetry != null)
                        TextButton(
                          onPressed: onRetry,
                          child: const Text('Retry save'),
                        ),
                      done,
                    ],
                  ),
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: statusText),
                const SizedBox(width: 12),
                done,
              ],
            );
          },
        ),
      ),
    );
  }
}
