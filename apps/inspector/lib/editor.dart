import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import 'store.dart';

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
    await writes;
    await _persistDraft(
      text.text,
      awaitingCamera: source == ImageSource.camera,
    );
    final file =
        await (widget.pickPhoto?.call(source) ??
            ImagePicker().pickImage(
              source: source,
              requestFullMetadata: false,
            ));
    if (file == null) {
      await _persistDraft(text.text, awaitingCamera: false);
      return;
    }
    if (!mounted) return;
    final photo = (id: const Uuid().v4(), bytes: await file.readAsBytes());
    await writes;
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
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: const Color(0xff102433),
        child: SafeArea(
          child: Column(
            children: [
              AppBar(
                automaticallyImplyLeading: false,
                title: Text('Photo ${index + 1} of ${photos.length}'),
                actions: [
                  IconButton(
                    tooltip: 'Close photo',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Expanded(
                child: InteractiveViewer(
                  maxScale: 6,
                  child: Center(
                    child: Image.memory(
                      photos[index].bytes,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Text(
                        'Photo preview unavailable.',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Observation ${widget.pin.number}  ·  Page ${widget.pin.page}',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
    if (failed) {
      return SafeArea(
        child: ListTile(
          title: const Text(
            'Photos could not be loaded. Your draft was not changed.',
          ),
          trailing: TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ),
      );
    }
    // Do not autofocus a read-only field: some mobile and web IMEs cache its
    // initial input connection and discard otherwise valid edits.
    if (opening) {
      return const SafeArea(
        child: ListTile(title: Text('Opening observation…')),
      );
    }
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) finish();
      },
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          18,
          12,
          18,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (MediaQuery.sizeOf(context).width > 420) ...[
                  CircleAvatar(
                    backgroundColor: const Color(0xff174fcc),
                    foregroundColor: Colors.white,
                    child: Text('${widget.pin.number}'),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Observation ${widget.pin.number}',
                        style: Theme.of(context).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        'Page ${widget.pin.page}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (hasSaved)
                  IconButton(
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
                    tooltip: 'Delete observation',
                    icon: const Icon(Icons.delete_outline),
                  ),
                FilledButton(
                  onPressed: busy ? null : () => finish(),
                  child: const Text('Done'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: text,
              autofocus: true,
              readOnly: busy,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Observation',
                hintText: 'What did you see here?',
                alignLabelWithHint: true,
              ),
              onChanged: save,
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(
                    error != null
                        ? Icons.error_outline
                        : hasSaved && !saving
                        ? Icons.check_circle_outline
                        : Icons.phone_android,
                    size: 16,
                    color: error == null
                        ? const Color(0xff44596a)
                        : Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Semantics(
                      liveRegion: error != null,
                      child: Text(
                        status,
                        style: TextStyle(
                          color: error == null
                              ? const Color(0xff44596a)
                              : Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                  if (saveFailed)
                    TextButton(
                      onPressed: busy ? null : () => save(text.text),
                      child: const Text('Retry save'),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              runSpacing: 2,
              children: [
                if (camera)
                  TextButton.icon(
                    onPressed: busy ? null : () => attach(ImageSource.camera),
                    icon: const Icon(Icons.photo_camera_outlined),
                    label: const Text('Camera'),
                  ),
                TextButton.icon(
                  onPressed: busy ? null : () => attach(ImageSource.gallery),
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Add photo'),
                ),
                if (widget.recent.isNotEmpty)
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () => setState(() => showRecent = !showRecent),
                    icon: Icon(showRecent ? Icons.expand_less : Icons.history),
                    label: const Text('Reuse a note'),
                  ),
              ],
            ),
            if (showRecent && suggestions.isEmpty)
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text('No matching notes from this drawing.'),
              ),
            if (showRecent)
              for (final s in suggestions)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.history),
                  title: Text(s, maxLines: 2, overflow: TextOverflow.ellipsis),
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
                          save(s);
                        },
                ),
            if (photos.isNotEmpty) const SizedBox(height: 8),
            if (photos.isNotEmpty)
              SizedBox(
                height: 96,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: photos.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final photo = photos[i];
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Stack(
                        children: [
                          Semantics(
                            button: true,
                            label: 'View photo ${i + 1}',
                            child: InkWell(
                              onTap: busy ? null : () => preview(i),
                              child: Image.memory(
                                photo.bytes,
                                cacheWidth: 256,
                                width: 110,
                                height: 96,
                                fit: BoxFit.cover,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) => const SizedBox(
                                  width: 110,
                                  height: 96,
                                  child: Center(child: Text('No preview')),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            right: 0,
                            child: IconButton.filledTonal(
                              tooltip: 'Remove photo ${i + 1}',
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: busy
                                  ? null
                                  : () => removePhoto(photo, i + 1),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
