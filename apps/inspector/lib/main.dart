import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:uuid/uuid.dart';

import 'editor.dart';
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
  late Future<List<Drawing>> documents = widget.store.drawings();
  bool busy = false;

  Future<void> open([Drawing? selected]) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final Uint8List bytes;
      final Drawing drawing;
      if (selected == null) {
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
        documents = widget.store.drawings();
      } else {
        drawing = selected;
        bytes = await widget.store.pdf(drawing.id);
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
              'Could not open the PDF. Check the file and available storage.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Inspector Assistant'),
      leading: const Icon(Icons.architecture),
    ),
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 36),
          children: [
            const Text(
              'ON THIS DEVICE',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: blue,
                fontSize: 12,
                letterSpacing: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Site inspections',
              style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w700,
                color: ink,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Open a plan, elevation or section. Tap the drawing to add a note and photos.',
            ),
            const SizedBox(height: 22),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: busy ? null : () => open(),
                icon: const Icon(Icons.add),
                label: const Text('Import PDF'),
              ),
            ),
            const SizedBox(height: 24),
            if (busy) const LinearProgressIndicator(),
            FutureBuilder(
              future: documents,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Text(
                    'Local storage unavailable. Check browser permissions or disk space.',
                  );
                }
                if (!snapshot.hasData) return const LinearProgressIndicator();
                return Column(
                  children: [
                    for (final d in snapshot.requireData)
                      Card(
                        elevation: 0,
                        margin: const EdgeInsets.only(bottom: 10),
                        color: Colors.white,
                        child: ListTile(
                          leading: const Icon(Icons.map_outlined, color: blue),
                          title: Text(d.name),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => open(d),
                        ),
                      ),
                  ],
                );
              },
            ),
            const Divider(height: 32),
            const Text(
              'Local drafts only. Clearing site or app data removes inspections. Use sample files for development.',
              style: TextStyle(color: Color(0xff526477)),
            ),
          ],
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
  Pin? editing;

  Future<void> edit(Pin pin) async {
    if (editing != null) return;
    setState(() => editing = pin);
    try {
      await showModalBottomSheet<void>(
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
      if (mounted) setState(() => pins = latest);
    } finally {
      if (mounted) setState(() => editing = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.drawing.name, style: const TextStyle(fontSize: 16)),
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
                    builder: (context) => ListView(
                      children: [
                        for (final p in pins)
                          ListTile(
                            leading: CircleAvatar(child: Text('${p.number}')),
                            title: Text(
                              p.note.isEmpty ? 'Photos only' : p.note,
                            ),
                            subtitle: Text('Page ${p.page}'),
                            onTap: () => Navigator.pop(context, p),
                          ),
                      ],
                    ),
                  );
                  if (selected != null && mounted) edit(selected);
                },
          icon: const Icon(Icons.list_alt),
          label: Text(pins.length == 1 ? '1 note' : '${pins.length} notes'),
        ),
      ],
    ),
    body: PdfViewer.data(
      widget.bytes,
      sourceName: widget.drawing.id,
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
                edit(
                  hit ??
                      (
                        id: const Uuid().v4(),
                        number: pins.isEmpty ? 1 : pins.last.number + 1,
                        page: page.pageNumber,
                        x: (point.dx / rect.width).clamp(0.0, 1.0),
                        y: (point.dy / rect.height).clamp(0.0, 1.0),
                        note: '',
                      ),
                );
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
    bottomNavigationBar: const SafeArea(
      child: Padding(
        padding: EdgeInsets.all(14),
        child: Text(
          'Tap to add a note  ·  Tap a number to edit',
          textAlign: TextAlign.center,
        ),
      ),
    ),
  );
}
