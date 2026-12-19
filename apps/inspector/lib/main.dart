import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:uuid/uuid.dart';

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

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Inspector Assistant'),
      leading: const Icon(Icons.architecture),
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
            children: [
              Text(
                'Site inspections',
                style: Theme.of(context).textTheme.headlineMedium
                    ?.copyWith(color: ink, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              const Text(
                'Tap a point on a drawing to record what you see. Add photos if you need them.',
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.icon(
                    onPressed: busy ? null : () => open(),
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Import PDF'),
                  ),
                  TextButton.icon(
                    onPressed: busy ? null : () => open(sample: true),
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Try a sample drawing'),
                  ),
                ],
              ),
              const SizedBox(height: 28),
              Text(
                'Your drawings',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(color: ink, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              if (busy)
                const LinearProgressIndicator(
                  semanticsLabel: 'Opening drawing',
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
                                  () =>
                                      documents = widget.store.libraryEntries(),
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
                  if (records.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'No drawings yet. Import a sample PDF or try the training drawing above.',
                      ),
                    );
                  }
                  return Material(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (final (index, entry) in records.indexed) ...[
                          if (index > 0) const Divider(height: 1),
                          ListTile(
                            enabled: !busy,
                            leading: const Icon(
                              Icons.picture_as_pdf_outlined,
                              color: blue,
                            ),
                            title: Text(
                              entry.drawing.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              entry.count == 1
                                  ? '1 observation'
                                  : '${entry.count} observations',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => open(selected: entry.drawing),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
              const Divider(height: 36),
              const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.phone_android, size: 19, color: Color(0xff526477)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Local drafts only. Use sample files. Clearing this app or browser’s data removes your work. Exported reports are documents, not restorable backups.',
                      style: TextStyle(color: Color(0xff425767)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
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
        IconButton(
          tooltip: 'Export report',
          icon: const Icon(Icons.ios_share),
          onPressed: pins.isEmpty || editing != null
              ? null
              : () => showInspectionReport(
                  context,
                  store: widget.store,
                  drawing: widget.drawing,
                ),
        ),
      ],
    ),
    body: PdfViewer.data(
      widget.bytes,
      sourceName: widget.drawing.id,
      controller: viewer,
      params: PdfViewerParams(
        backgroundColor: const Color(0xffdce3ea),
        pageOverlaysBuilder: (context, rect, page) => [
          Positioned.fill(
            child: PdfOverlayInteractionRegion(
              onTap: (details) {
                final point = details.localPosition;
                final onPage = pins.where((p) => p.page == page.pageNumber);
                Pin? hit;
                double nearest = 20;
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
              left: p.x * rect.width - 14,
              top: p.y * rect.height - 14,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: blue,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: SizedBox.square(
                    dimension: 28,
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
    bottomNavigationBar: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          children: [
            Icon(
              lastSaved == null
                  ? Icons.touch_app_outlined
                  : Icons.check_circle_outline,
              color: ink,
              size: 19,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                liveRegion: lastSaved != null,
                child: Text(
                  lastSaved ?? 'Tap the drawing to start an observation.',
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
