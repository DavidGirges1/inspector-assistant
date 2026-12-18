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
  bool busy = true, failed = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      photos.addAll(await widget.store.photos(widget.pin.id));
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
    // Serialize edits so a slow write never overwrites newer text.
    writes = writes.then((_) async {
      try {
        await widget.store.save(widget.drawing, widget.pin, note);
        if (mounted && error != null) setState(() => error = null);
      } catch (_) {
        if (mounted) {
          setState(
            () => error = 'Could not save. Check device storage and try again.',
          );
        }
      }
    });
    return writes;
  }

  Future<void> action(Future<void> Function() run) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await run();
    } catch (_) {
      error = 'Could not complete the change. Check permissions and storage.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> attach(ImageSource source) => action(() async {
    final file = await ImagePicker().pickImage(
      source: source,
      requestFullMetadata: false,
    );
    if (file == null) return;
    await save(text.text);
    if (error != null) return;
    final photo = (id: const Uuid().v4(), bytes: await file.readAsBytes());
    await widget.store.attach(widget.pin.id, photo);
    photos.add(photo);
  });

  Future<void> finish({bool delete = false}) => action(() async {
    await writes;
    if (delete || (text.text.trim().isEmpty && photos.isEmpty)) {
      await widget.store.remove(widget.pin.id);
    } else {
      await save(text.text.trim());
    }
    if (mounted && error == null) Navigator.pop(context);
  });

  Future<void> confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this observation and its photos?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await finish(delete: true);
  }

  @override
  Widget build(BuildContext context) {
    final term = text.text.trim().toLowerCase();
    final suggestions = widget.recent
        .where((n) => n.toLowerCase().contains(term) && n.toLowerCase() != term)
        .take(3);
    final camera =
        kIsWeb ||
        [
          TargetPlatform.iOS,
          TargetPlatform.android,
        ].contains(defaultTargetPlatform);
    if (failed) {
      return ListTile(
        title: const Text('Could not load photos.'),
        trailing: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      );
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) finish();
      },
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          14,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Observation ${widget.pin.number}   ·   Page ${widget.pin.page}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  onPressed: busy ? null : confirmDelete,
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline),
                ),
                FilledButton(
                  onPressed: busy ? null : finish,
                  child: const Text('Done'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: text,
              autofocus: true,
              readOnly: busy,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(
                hintText: 'Write your observation',
              ),
              onChanged: (s) {
                setState(() {});
                save(s);
              },
            ),
            for (final s in suggestions)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.history),
                title: Text(s, maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: busy
                    ? null
                    : () {
                        setState(() => text.text = s);
                        save(s);
                      },
              ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Wrap(
              spacing: 8,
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
              ],
            ),
            if (photos.isNotEmpty)
              SizedBox(
                height: 100,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final photo in photos)
                      Stack(
                        children: [
                          Image.memory(
                            photo.bytes,
                            cacheWidth: 256,
                            width: 112,
                            height: 100,
                            fit: BoxFit.cover,
                          ),
                          Positioned(
                            right: 0,
                            child: IconButton.filledTonal(
                              tooltip: 'Remove photo',
                              icon: const Icon(Icons.close, size: 15),
                              onPressed: busy
                                  ? null
                                  : () => action(() async {
                                      await widget.store.detach(photo.id);
                                      photos.remove(photo);
                                    }),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
