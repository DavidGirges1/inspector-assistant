import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:uuid/uuid.dart';

import 'backup.dart';
import 'editor.dart';
import 'observation_index.dart';
import 'report/inspection_report.dart';
import 'store.dart';

const ink = Color(0xff122f42);
const blue = Color(0xff174fcc);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(InspectorApp(store: SiteStore.local()));
}

class InspectorApp extends StatelessWidget {
  const InspectorApp({super.key, required this.store});
  final SiteStore store;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Inspector Assistant',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: blue,
        primary: blue,
        surface: Colors.white,
      ),
      scaffoldBackgroundColor: const Color(0xfff4f6f9),
      appBarTheme: const AppBarTheme(
        backgroundColor: ink,
        foregroundColor: Colors.white,
        centerTitle: false,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
      ),
      dialogTheme: const DialogThemeData(backgroundColor: Colors.white),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(minimumSize: const Size(48, 46)),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    ),
    home: Library(store: store),
  );
}

class Library extends StatefulWidget {
  const Library({super.key, required this.store});
  final SiteStore store;
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  late Future<List<DrawingEntry>> documents = widget.store.libraryEntries();
  bool busy = false;

  Future<void> open({Drawing? selected, bool sample = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final Uint8List bytes;
      final Drawing drawing;
      if (selected != null) {
        drawing = selected;
        bytes = await widget.store.pdf(drawing.id);
      } else if (sample) {
        final asset = await rootBundle.load('assets/training-sheet.pdf');
        drawing = await widget.store.openSample(
          asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
        );
        bytes = await widget.store.pdf(drawing.id);
      } else {
        const pdf = XTypeGroup(
          label: 'PDF',
          extensions: ['pdf'],
          mimeTypes: ['application/pdf'],
          uniformTypeIdentifiers: ['com.adobe.pdf'],
        );
        final f = await openFile(acceptedTypeGroups: [pdf]);
        if (f == null) return;
        bytes = await f.readAsBytes();
        if (!String.fromCharCodes(bytes.take(1024)).contains('%PDF-')) {
          throw const FormatException();
        }
        await countPages(bytes);
        drawing = await widget.store.importPdf(f.name, bytes);
      }
      final pins = await widget.store.pins(drawing.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DrawingView(
            drawing: drawing,
            bytes: bytes,
            store: widget.store,
            initial: pins,
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not open this drawing. Check the PDF and available device storage.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          documents = widget.store.libraryEntries();
        });
      }
    }
  }

  void notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<int> countPages(Uint8List bytes) async {
    await pdfrxFlutterInitialize();
    final doc = await PdfDocument.openData(bytes);
    try {
      if (doc.pages.isEmpty) throw const FormatException();
      return doc.pages.length;
    } finally {
      await doc.dispose();
    }
  }

  Future<void> manage({DrawingEntry? entry, bool delete = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (entry == null) {
        const backup = XTypeGroup(
          label: 'Inspector backup',
          extensions: ['iab'],
          uniformTypeIdentifiers: ['public.data'],
        );
        final file = await openFile(acceptedTypeGroups: [backup]);
        if (file == null) return;
        if (await file.length() > maxBackupSize) {
          throw const FormatException(
            'This file exceeds the 136 MiB backup limit.',
          );
        }
        final drawing = await restoreBackup(
          widget.store,
          await file.readAsBytes(),
          countPages: countPages,
        );
        notify('Restored ${drawing.name} as a separate draft.');
        return;
      }
      final drawing = entry.drawing;
      final data = delete ? null : await createBackup(widget.store, drawing);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(delete ? 'Delete this draft?' : 'Back up inspection'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  drawing.name,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(description(entry)),
                const SizedBox(height: 14),
                Text(
                  delete
                      ? 'This permanently removes the drawing, notes and photos from this device. Save a backup first if you may need them again.'
                      : 'The .iab file includes the original drawing, notes and photos with any location data. It is unencrypted. Keep it private and store a copy away from this device.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: delete
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    )
                  : null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(delete ? 'Delete draft' : 'Save backup'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      if (delete) {
        await widget.store.deleteDrawing(drawing.id);
        notify('Draft deleted from this device.');
      } else {
        final result = await FileSaver.instance.saveAs(
          name: 'inspection-${DateTime.now().millisecondsSinceEpoch}',
          bytes: data!,
          fileExtension: 'iab',
          mimeType: MimeType.other,
        );
        if (result != null) {
          notify(
            kIsWeb
                ? 'Backup download requested. Check your downloads.'
                : 'Backup saved.',
          );
        }
      }
    } on FormatException catch (e) {
      notify(
        e.message.isEmpty
            ? 'Cannot read this backup. Choose another .iab file.'
            : e.message,
      );
    } catch (_) {
      notify(
        'Could not complete the action. Check the file and available storage, then try again.',
      );
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          documents = widget.store.libraryEntries();
        });
      }
    }
  }

  String description(DrawingEntry entry) {
    final ref = entry.drawing.id == SiteStore.sampleId
        ? 'Sample'
        : 'Draft ${entry.drawing.id.substring(0, 6).toUpperCase()}';
    return '$ref  ·  ${entry.count} ${entry.count == 1 ? 'observation' : 'observations'}';
  }

  Widget drawingTile(DrawingEntry entry) => Row(
    children: [
      Expanded(
        child: ListTile(
          enabled: !busy,
          contentPadding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
          leading: const Icon(Icons.picture_as_pdf_outlined, color: blue),
          title: Text(
            entry.drawing.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
          ),
          subtitle: Text(description(entry)),
          onTap: () => open(selected: entry.drawing),
        ),
      ),
      PopupMenuButton<String>(
        tooltip: 'Draft options',
        enabled: !busy,
        onSelected: (action) =>
            manage(entry: entry, delete: action == 'delete'),
        itemBuilder: (context) => [
          const PopupMenuItem(
            value: 'backup',
            child: Text('Back up inspection'),
          ),
          PopupMenuItem(
            value: 'delete',
            child: Text(
              'Delete draft',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
      ),
      const SizedBox(width: 6),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Inspector Assistant'),
        leading: const Icon(Icons.architecture),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: ListView(
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 32 : 18,
                vertical: wide ? 40 : 22,
              ),
              children: [
                Text(
                  'Site inspections',
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Pin observations to a drawing, attach photos and export a draft report.',
                  style: TextStyle(color: Color(0xff425767), fontSize: 16),
                ),
                const SizedBox(height: 22),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: busy ? null : () => open(),
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Import PDF'),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy ? null : () => open(sample: true),
                      icon: const Icon(Icons.map_outlined),
                      label: const Text('Try a sample drawing'),
                    ),
                    TextButton.icon(
                      onPressed: busy ? null : () => manage(),
                      icon: const Icon(Icons.restore),
                      label: const Text('Restore backup'),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 20,
                      color: Color(0xff526477),
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Local drafts only. Use sample files. Back up drafts before clearing app or browser data.',
                        style: TextStyle(
                          color: Color(0xff425767),
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 30),
                Text(
                  'On this device',
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                if (busy)
                  const LinearProgressIndicator(
                    semanticsLabel: 'Working on this device',
                  ),
                FutureBuilder<List<DrawingEntry>>(
                  future: documents,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Local storage is unavailable. Check browser permissions or disk space.',
                          ),
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => setState(
                                    () => documents = widget.store
                                        .libraryEntries(),
                                  ),
                            child: const Text('Retry'),
                          ),
                        ],
                      );
                    }
                    if (!snapshot.hasData) {
                      return const LinearProgressIndicator(
                        semanticsLabel: 'Loading local drawings',
                      );
                    }
                    final records = snapshot.requireData;
                    return Material(
                      color: Colors.white,
                      shape: RoundedRectangleBorder(
                        side: const BorderSide(color: Color(0xffd5e0e9)),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: records.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(28),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.folder_open_outlined,
                                    size: 40,
                                    color: blue,
                                  ),
                                  SizedBox(height: 10),
                                  Text(
                                    'No drafts yet',
                                    style: TextStyle(
                                      color: ink,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 18,
                                    ),
                                  ),
                                  SizedBox(height: 6),
                                  Text(
                                    'Import a test PDF or open the sample drawing to start.',
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            )
                          : Column(
                              children: [
                                for (final (i, entry) in records.indexed) ...[
                                  if (i > 0) const Divider(height: 1),
                                  drawingTile(entry),
                                ],
                              ],
                            ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DrawingView extends StatefulWidget {
  const DrawingView({
    super.key,
    required this.drawing,
    required this.bytes,
    required this.store,
    required this.initial,
  });
  final Drawing drawing;
  final Uint8List bytes;
  final SiteStore store;
  final List<Pin> initial;
  @override
  State<DrawingView> createState() => _DrawingViewState();
}

class _DrawingViewState extends State<DrawingView> {
  late List<Pin> pins = widget.initial;
  final viewer = PdfViewerController();
  Pin? editing;
  String? lastSaved;
  bool preparing = false;

  Future<void> newPin(int page, double x, double y) async {
    if (preparing || editing != null) return;
    preparing = true;
    try {
      final number = await widget.store.nextPinNumber(widget.drawing.id);
      if (!mounted) return;
      await edit((
        id: const Uuid().v4(),
        number: number,
        page: page,
        x: x,
        y: y,
        note: '',
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not start a point. Check device storage and try again.',
            ),
          ),
        );
      }
    } finally {
      preparing = false;
    }
  }

  Future<void> edit(Pin pin) async {
    if (editing != null) return;
    setState(() => editing = pin);
    try {
      final outcome = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => NoteEditor(
          store: widget.store,
          drawing: widget.drawing.id,
          pin: pin,
          recent: pins.reversed
              .where((p) => p.id != pin.id)
              .map((p) => p.note.trim())
              .where((s) => s.isNotEmpty)
              .toSet()
              .toList(),
        ),
      );
      final latest = await widget.store.pins(widget.drawing.id);
      if (mounted) {
        setState(() {
          pins = latest;
          if (outcome == 'saved') {
            lastSaved = 'Observation ${pin.number} saved on this device';
          }
          if (outcome == 'deleted') {
            lastSaved = 'Observation ${pin.number} removed';
          }
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not refresh the drawing. Reopen it to check your local notes.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => editing = null);
    }
  }

  int page = 1, total = 0;

  void export() => showInspectionReport(
    context,
    store: widget.store,
    drawing: widget.drawing,
  );

  Widget toolbar() {
    final wide = MediaQuery.sizeOf(context).width >= 680;
    final status = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          lastSaved == null
              ? Icons.touch_app_outlined
              : Icons.check_circle_outline,
          color: lastSaved == null ? ink : const Color(0xff136753),
          size: 19,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Semantics(
            liveRegion: lastSaved != null,
            child: Text(
              lastSaved ?? 'Tap the drawing to start an observation.',
              style: const TextStyle(color: ink),
            ),
          ),
        ),
      ],
    );
    final controls = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.center,
      children: [
        IconButton(
          tooltip: 'Previous page',
          onPressed: page <= 1
              ? null
              : () => viewer.goToPage(pageNumber: page - 1),
          icon: const Icon(Icons.chevron_left),
        ),
        Text(
          total == 0 ? '…' : '$page / $total',
          semanticsLabel: 'Page $page of $total',
          style: const TextStyle(color: ink, fontWeight: FontWeight.bold),
        ),
        IconButton(
          tooltip: 'Next page',
          onPressed: page >= total
              ? null
              : () => viewer.goToPage(pageNumber: page + 1),
          icon: const Icon(Icons.chevron_right),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Zoom out',
          onPressed: total == 0 ? null : () => viewer.zoomDown(),
          icon: const Icon(Icons.remove),
        ),
        IconButton(
          tooltip: 'Zoom in',
          onPressed: total == 0 ? null : () => viewer.zoomUp(),
          icon: const Icon(Icons.add),
        ),
      ],
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: wide ? 18 : 8,
          vertical: wide ? 4 : 6,
        ),
        child: wide
            ? Row(
                children: [
                  Expanded(child: status),
                  controls,
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [controls, status],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.drawing.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 16),
      ),
      actions: [
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white70,
          ),
          onPressed: pins.isEmpty
              ? null
              : () async {
                  final selected = await showModalBottomSheet<Pin>(
                    context: context,
                    showDragHandle: true,
                    isScrollControlled: true,
                    useSafeArea: true,
                    builder: (_) => ObservationIndex(pins: pins),
                  );
                  if (selected == null || !mounted) return;
                  if (viewer.isReady) {
                    await viewer.goToPage(pageNumber: selected.page);
                  }
                  if (mounted) await edit(selected);
                },
          icon: const Icon(Icons.list_alt),
          label: Text(pins.length == 1 ? '1 note' : '${pins.length} notes'),
        ),
        if (MediaQuery.sizeOf(context).width >= 680)
          Padding(
            padding: const EdgeInsets.only(right: 14, left: 8),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: ink,
                disabledForegroundColor: Colors.white70,
                disabledBackgroundColor: Colors.white12,
              ),
              onPressed: pins.isEmpty || editing != null ? null : export,
              icon: const Icon(Icons.ios_share, size: 18),
              label: const Text('Export report'),
            ),
          )
        else
          IconButton(
            tooltip: 'Export report',
            disabledColor: Colors.white60,
            icon: const Icon(Icons.ios_share),
            onPressed: pins.isEmpty || editing != null ? null : export,
          ),
      ],
    ),
    body: PdfViewer.data(
      widget.bytes,
      sourceName: widget.drawing.id,
      controller: viewer,
      params: PdfViewerParams(
        backgroundColor: const Color(0xffdce3ea),
        onViewerReady: (doc, controller) {
          if (mounted) setState(() => total = doc.pages.length);
        },
        onPageChanged: (number) {
          if (mounted && number != null && number != page) {
            setState(() => page = number);
          }
        },
        pageOverlaysBuilder: (context, rect, page) => [
          Positioned.fill(
            child: PdfOverlayInteractionRegion(
              onTap: (details) {
                final point = details.localPosition;
                final onPage = pins.where((p) => p.page == page.pageNumber);
                Pin? hit;
                double nearest = 22;
                for (final p in onPage) {
                  final distance =
                      (point - Offset(rect.width * p.x, rect.height * p.y))
                          .distance;
                  if (distance < nearest) {
                    hit = p;
                    nearest = distance;
                  }
                }
                if (hit != null) {
                  edit(hit);
                } else {
                  newPin(
                    page.pageNumber,
                    (point.dx / rect.width).clamp(0.0, 1.0),
                    (point.dy / rect.height).clamp(0.0, 1.0),
                  );
                }
                return true;
              },
              child: const ColoredBox(color: Colors.transparent),
            ),
          ),
          for (final p in [
            ...pins,
            if (editing case final draft?
                when !pins.any((p) => p.id == draft.id))
              draft,
          ].where((p) => p.page == page.pageNumber))
            Positioned(
              left: p.x * rect.width - 16,
              top: p.y * rect.height - 16,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: blue,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: SizedBox.square(
                    dimension: 32,
                    child: Center(
                      child: Text(
                        '${p.number}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
    bottomNavigationBar: toolbar(),
  );
}
