import 'package:flutter/foundation.dart';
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
  });
  final SiteStore store;
  final String drawing;
  final Pin pin;
  final List<String> recent;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> {
  late final text = TextEditingController(text: widget.pin.note);
  final photos = <Photo>[];
  Future<void> writes = Future.value();
  int revision = 0, persistedRevision = 0;
  bool busy = true, failed = false, showRecent = false;
  late bool hasSaved = widget.pin.note.isNotEmpty;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final existing = await widget.store.photos(widget.pin.id);
      if (!mounted) return;
      photos.addAll(existing);
      hasSaved = hasSaved || existing.isNotEmpty;
    } catch (_) {
      failed = true;
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> save(String note) {
    final current = ++revision;
    setState(() => error = null);
    // Serialize edits. Only the latest acknowledged write can say "saved".
    writes = writes.then((_) async {
      try {
        await widget.store.save(widget.drawing, widget.pin, note);
        if (mounted && revision == current) {
          setState(() {
            hasSaved = true;
            persistedRevision = current;
            error = null;
          });
        }
      } catch (_) {
        if (mounted && revision == current) {
          setState(
            () => error = 'Not saved. Check device storage, then retry.',
          );
        }
      }
    });
    return writes;
  }

  Future<void> action(Future<void> Function() change) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await change();
    } catch (_) {
      error =
          'Change not saved. Check permissions and device storage, then retry.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> attach(ImageSource source) => action(() async {
    final file = await ImagePicker().pickImage(
      source: source,
      requestFullMetadata: false,
    );
    if (file == null || !mounted) return;
    final photo = (id: const Uuid().v4(), bytes: await file.readAsBytes());
    await writes;
    await widget.store.saveWithPhoto(
      widget.drawing,
      widget.pin,
      text.text,
      photo,
    );
    if (!mounted) return;
    photos.add(photo);
    hasSaved = true;
    persistedRevision = revision;
    error = null;
  });

  Future<void> finish({bool delete = false}) => action(() async {
    await writes;
    final blank = text.text.trim().isEmpty && photos.isEmpty;
    if (delete || blank) {
      await widget.store.remove(widget.pin.id);
      if (mounted) Navigator.pop(context, hasSaved ? 'deleted' : 'discarded');
      return;
    }
    await save(text.text.trim());
    if (mounted && error == null) Navigator.pop(context, 'saved');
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
    final term = text.text.trim().toLowerCase();
    final suggestions = widget.recent
        .where((n) => n.toLowerCase().contains(term) && n.toLowerCase() != term)
        .take(3)
        .toList();
    final camera = [
      TargetPlatform.iOS,
      TargetPlatform.android,
    ].contains(defaultTargetPlatform);
    final saving = revision != persistedRevision;
    final status = error != null
        ? error!
        : saving
        ? 'Saving on this device…'
        : hasSaved
        ? 'Saved on this device'
        : 'Only stored on this device';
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
                          Image.memory(
                            photo.bytes,
                            cacheWidth: 256,
                            width: 110,
                            height: 96,
                            fit: BoxFit.cover,
                            semanticLabel: 'Photo ${i + 1} of ${photos.length}',
                            errorBuilder: (_, _, _) => const SizedBox(
                              width: 110,
                              height: 96,
                              child: Center(child: Text('No preview')),
                            ),
                          ),
                          Positioned(
                            right: 0,
                            child: IconButton.filledTonal(
                              tooltip: 'Remove photo ${i + 1}',
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: busy
                                  ? null
                                  : () async {
                                      if (await confirm(
                                            'Remove photo ${i + 1} from this point?',
                                            'Remove',
                                          ) &&
                                          mounted) {
                                        await action(() async {
                                          await widget.store.detach(photo.id);
                                          photos.remove(photo);
                                        });
                                      }
                                    },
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
