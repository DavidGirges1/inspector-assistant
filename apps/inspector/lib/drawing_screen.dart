part of 'main.dart';

class DrawingView extends StatefulWidget {
  const DrawingView({
    super.key,
    required this.drawing,
    required this.bytes,
    required this.store,
    required this.initial,
    required this.updater,
    required this.tabGuard,
    this.initialDraft,
  });
  final Drawing drawing;
  final Uint8List bytes;
  final SiteStore store;
  final List<Pin> initial;
  final AppUpdater updater;
  final TabGuard tabGuard;
  final EditorDraft? initialDraft;
  @override
  State<DrawingView> createState() => _DrawingViewState();
}

class _DrawingViewState extends State<DrawingView> {
  late List<Pin> pins = widget.initial;
  final viewer = PdfViewerController();
  Pin? editing;
  String? selectedId;
  bool panelOpen = true;
  final registerSearch = TextEditingController();
  int resizeEpoch = 0;
  bool preparing = false;
  bool openElsewhere = false;
  StreamSubscription<String>? _changeSub;
  StreamSubscription<Set<String>>? _conflictSub;

  @override
  void initState() {
    super.initState();
    widget.tabGuard.setActiveDrawing(widget.drawing.id);
    openElsewhere = widget.tabGuard.isDrawingOpenElsewhere(widget.drawing.id);
    _conflictSub = widget.tabGuard.openDrawingsElsewhere.listen((active) {
      final elsewhere = active.contains(widget.drawing.id);
      if (mounted && elsewhere != openElsewhere) {
        setState(() => openElsewhere = elsewhere);
      }
    });
    _changeSub = widget.tabGuard.dataChanges.listen((drawingId) async {
      if (drawingId == widget.drawing.id && editing == null && mounted) {
        final latest = await widget.store.pins(widget.drawing.id);
        if (mounted && editing == null) setState(() => pins = latest);
      }
    });
    final draft = widget.initialDraft;
    if (draft != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await edit((
          id: draft.pinId,
          number: draft.number,
          page: draft.page,
          x: draft.x,
          y: draft.y,
          note: draft.note,
        ));
      });
    }
  }

  @override
  void dispose() {
    registerSearch.dispose();
    _changeSub?.cancel();
    _conflictSub?.cancel();
    widget.tabGuard.setActiveDrawing(null);
    widget.tabGuard.setBusy(false);
    widget.updater.setBusy(false);
    super.dispose();
  }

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
    widget.updater.setBusy(true);
    widget.tabGuard.setBusy(true);
    try {
      final editor = NoteEditor(
        store: widget.store,
        drawing: widget.drawing.id,
        pin: pin,
        onSaved: () => widget.tabGuard.notifyDataChanged(widget.drawing.id),
        recent: pins.reversed
            .where((p) => p.id != pin.id)
            .map((p) => p.note.trim())
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList(),
      );
      final outcome = MediaQuery.sizeOf(context).width >= 840
          ? await showDialog<String>(
              context: context,
              barrierDismissible: false,
              builder: (ctx) => Dialog(
                clipBehavior: Clip.antiAlias,
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 600,
                    maxHeight: 680,
                  ),
                  child: editor,
                ),
              ),
            )
          : await showModalBottomSheet<String>(
              context: context,
              isScrollControlled: true,
              useSafeArea: true,
              isDismissible: false,
              enableDrag: false,
              builder: (_) => editor,
            );
      final latest = await widget.store.pins(widget.drawing.id);
      if (outcome == 'saved' || outcome == 'deleted') {
        widget.tabGuard.notifyDataChanged(widget.drawing.id);
      }
      if (mounted) {
        setState(() {
          pins = latest;
          if (outcome == 'saved') selectedId = pin.id;
          if (outcome == 'deleted' && selectedId == pin.id) selectedId = null;
        });
        if (outcome == 'saved' || outcome == 'deleted') {
          final message = outcome == 'saved'
              ? 'Observation ${pin.number} saved on this device'
              : 'Observation ${pin.number} removed';
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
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
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      if (mounted) setState(() => editing = null);
    }
  }

  Future<void> pickOverlappingPin(
    List<Pin> matches,
    int pageNumber,
    double nx,
    double ny,
  ) async {
    final choice = await showModalBottomSheet<Object?>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                'Nearby observations',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
            ),
            for (final p in matches)
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: blue,
                  foregroundColor: Colors.white,
                  child: Text('${p.number}'),
                ),
                title: Text(
                  p.note.isEmpty ? 'Photos only' : p.note,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('Page ${p.page}'),
                onTap: () => Navigator.pop(ctx, p),
              ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.add_location_alt_outlined, color: blue),
              title: const Text('Add a new observation here'),
              onTap: () => Navigator.pop(ctx, 'new'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (choice is Pin) {
      await edit(choice);
    } else if (choice == 'new') {
      await newPin(pageNumber, nx, ny);
    }
  }

  int page = 1, total = 0;

  Future<void> export() async {
    widget.updater.setBusy(true);
    widget.tabGuard.setBusy(true);
    try {
      await showInspectionReport(
        context,
        store: widget.store,
        drawing: widget.drawing,
      );
    } finally {
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
    }
  }

  Duration get viewMotion => MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : const Duration(milliseconds: 180);

  Future<void> revealAnchor(int targetPage, double x, double y) async {
    if (!viewer.isReady ||
        targetPage < 1 ||
        targetPage > viewer.layout.pageLayouts.length) {
      return;
    }
    final rect = viewer.layout.pageLayouts[targetPage - 1];
    final offset = Offset(
      rect.left + rect.width * x,
      rect.top + rect.height * y,
    );
    // Only pan if the actual anchor is offscreen. Do not reset zoom merely
    // because the engineer selects a different observation.
    await viewer.ensureVisible(
      Rect.fromCenter(center: offset, width: 1, height: 1),
      margin: 24,
      duration: viewMotion,
    );
  }

  Future<void> selectPin(Pin pin) async {
    if (editing != null || preparing) return;
    preparing = true;
    setState(() => selectedId = pin.id);
    try {
      await revealAnchor(pin.page, pin.x, pin.y);
      if (mounted) await edit(pin);
    } finally {
      preparing = false;
    }
  }

  Future<void> openIndex() async {
    var requestPosition = false;
    final pin = await showModalBottomSheet<Pin>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => ObservationIndex(
        pins: pins,
        searchController: registerSearch,
        selectedId: selectedId,
        onPlace: total == 0
            ? null
            : () {
                requestPosition = true;
                Navigator.pop(ctx);
              },
      ),
    );
    if (!mounted) return;
    if (pin != null) {
      await selectPin(pin);
    } else if (requestPosition) {
      await placeByPosition();
    }
  }

  Future<void> placeByPosition() async {
    if (!viewer.isReady || total == 0 || editing != null || preparing) return;
    final targetPage = page;
    final point = await showDialog<Offset>(
      context: context,
      builder: (_) => DrawingPositionDialog(page: targetPage),
    );
    if (point != null && mounted) {
      await revealAnchor(targetPage, point.dx, point.dy);
      if (mounted) await newPin(targetPage, point.dx, point.dy);
    }
  }

  Future<void> jumpToPage() async {
    if (!viewer.isReady || total <= 1) return;
    final chosen = await showDialog<int>(
      context: context,
      builder: (_) => DrawingPageDialog(current: page, total: total),
    );
    if (chosen != null && mounted && viewer.isReady) {
      await viewer.goToPage(pageNumber: chosen, duration: viewMotion);
    }
  }

  Widget canvas() => PdfViewer.data(
    widget.bytes,
    sourceName: widget.drawing.id,
    controller: viewer,
    params: PdfViewerParams(
      backgroundColor: const Color(0xffdce3e8),
      onViewerReady: (doc, controller) {
        if (mounted) setState(() => total = doc.pages.length);
      },
      onPageChanged: (number) {
        if (mounted && number != null && page != number) {
          setState(() => page = number);
        }
      },
      onViewSizeChanged: (size, old, controller) {
        if (old == null || !controller.isReady || old.isEmpty || size.isEmpty) {
          return;
        }
        final epoch = ++resizeEpoch;
        final center = controller.value.calcPosition(old);
        final zoom = controller.currentZoom;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || epoch != resizeEpoch || !controller.isReady) return;
          unawaited(
            controller.goTo(
              controller.calcMatrixFor(center, zoom: zoom),
              duration: Duration.zero,
            ),
          );
        });
      },
      pageOverlaysBuilder: (context, rect, page) => [
        Positioned.fill(
          child: PdfOverlayInteractionRegion(
            onTap: (details) {
              final point = details.localPosition;
              final nx = (point.dx / rect.width).clamp(0.0, 1.0);
              final ny = (point.dy / rect.height).clamp(0.0, 1.0);
              final nearby = [
                for (final p in pins.where((p) => p.page == page.pageNumber))
                  if ((point - Offset(rect.width * p.x, rect.height * p.y))
                          .distance <=
                      26)
                    p,
              ];
              if (nearby.length > 1) {
                pickOverlappingPin(nearby, page.pageNumber, nx, ny);
              } else if (nearby.length == 1) {
                edit(nearby.single);
              } else {
                newPin(page.pageNumber, nx, ny);
              }
              return true;
            },
            child: const ColoredBox(color: Colors.transparent),
          ),
        ),
        Positioned.fill(
          child: DrawingPinMarkers(
            pageSize: rect.size,
            pins: [
              ...pins,
              if (editing case final draft?
                  when !pins.any((p) => p.id == draft.id))
                draft,
            ].where((p) => p.page == page.pageNumber).toList(),
            selectedId: editing?.id ?? selectedId,
          ),
        ),
      ],
    ),
  );

  Widget drawingTools({required bool showHint}) {
    final colors = Theme.of(context).colorScheme;
    final ready = total != 0;
    return Material(
      color: colors.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: LayoutBuilder(
              builder: (ctx, size) {
                final scale = MediaQuery.textScalerOf(ctx).scale(14) / 14;
                final collapsedZoom = size.maxWidth < 355 * scale;
                final pageInfo = '$page / $total';
                final pager = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Previous page',
                      onPressed: !ready || page <= 1
                          ? null
                          : () => viewer.goToPage(
                              pageNumber: page - 1,
                              duration: viewMotion,
                            ),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    if (total > 1)
                      Tooltip(
                        message: 'Go to page',
                        excludeFromSemantics: true,
                        child: TextButton(
                          onPressed: jumpToPage,
                          child: Text(
                            pageInfo,
                            semanticsLabel: 'Page $page of $total. Go to page.',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          ready ? pageInfo : '…',
                          semanticsLabel: ready
                              ? 'Page $page of $total'
                              : 'Loading page',
                          style: Theme.of(ctx).textTheme.labelLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Next page',
                      onPressed: !ready || page >= total
                          ? null
                          : () => viewer.goToPage(
                              pageNumber: page + 1,
                              duration: viewMotion,
                            ),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                );

                final zoomTools = ListenableBuilder(
                  listenable: viewer,
                  builder: (ctx, _) {
                    final available = ready && viewer.isReady;
                    final zoom = available
                        ? (viewer.currentZoom * 100).round()
                        : null;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!collapsedZoom)
                          IconButton(
                            tooltip: 'Zoom out',
                            onPressed: available
                                ? () => viewer.zoomDown(duration: viewMotion)
                                : null,
                            icon: const Icon(Icons.remove, size: 20),
                          ),
                        PopupMenuButton<String>(
                          enabled: available,
                          tooltip: 'Zoom options',
                          onSelected: (command) {
                            if (!viewer.isReady) return;
                            switch (command) {
                              case 'in':
                                unawaited(viewer.zoomUp(duration: viewMotion));
                              case 'out':
                                unawaited(
                                  viewer.zoomDown(duration: viewMotion),
                                );
                              case 'page':
                                unawaited(
                                  viewer.goTo(
                                    viewer.calcMatrixForFit(pageNumber: page),
                                    duration: viewMotion,
                                  ),
                                );
                              case 'width':
                                unawaited(
                                  viewer.goTo(
                                    viewer.calcMatrixFitWidthForPage(
                                      pageNumber: page,
                                    ),
                                    duration: viewMotion,
                                  ),
                                );
                            }
                          },
                          itemBuilder: (_) => [
                            if (collapsedZoom) ...[
                              const PopupMenuItem(
                                value: 'in',
                                child: Text('Zoom in'),
                              ),
                              const PopupMenuItem(
                                value: 'out',
                                child: Text('Zoom out'),
                              ),
                              const PopupMenuDivider(),
                            ],
                            const PopupMenuItem(
                              value: 'page',
                              child: Text('Fit page'),
                            ),
                            const PopupMenuItem(
                              value: 'width',
                              child: Text('Fit width'),
                            ),
                          ],
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: 48,
                              minWidth: 52,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (collapsedZoom) ...[
                                  const Icon(Icons.zoom_in, size: 18),
                                  const SizedBox(width: 4),
                                ],
                                Text(
                                  zoom == null ? '—' : '$zoom%',
                                  semanticsLabel: zoom == null
                                      ? 'Zoom unavailable'
                                      : 'Zoom $zoom percent',
                                  style: Theme.of(ctx).textTheme.labelLarge
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                const Icon(Icons.arrow_drop_down, size: 18),
                              ],
                            ),
                          ),
                        ),
                        if (!collapsedZoom)
                          IconButton(
                            tooltip: 'Zoom in',
                            onPressed: available
                                ? () => viewer.zoomUp(duration: viewMotion)
                                : null,
                            icon: const Icon(Icons.add, size: 20),
                          ),
                      ],
                    );
                  },
                );
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showHint && MediaQuery.sizeOf(ctx).height > 400)
                      Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          4,
                          7,
                          4,
                          0,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.add_location_alt_outlined,
                              size: 16,
                              color: colors.primary,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Tap the drawing to start an observation.',
                                style: Theme.of(ctx).textTheme.bodySmall
                                    ?.copyWith(color: colors.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ),
                      ),
                    OverflowBar(
                      alignment: MainAxisAlignment.spaceBetween,
                      overflowAlignment: OverflowBarAlignment.end,
                      spacing: 4,
                      children: [pager, zoomTools],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final largeType = MediaQuery.textScalerOf(context).scale(16) > 23;
    // Leave at least a useful drawing width beside the register. A large
    // tablet in portrait still needs the modal register, not a squeezed plan.
    final wide = size.width >= (largeType ? 1140 : 960);
    final showRegister = wide && panelOpen;
    final namedButtons = size.width >= (largeType ? 920 : 680);
    final observationsLabel = pins.length == 1
        ? '1 observation'
        : '${pins.length} observations';
    void notes() {
      if (wide) {
        setState(() => panelOpen = !panelOpen);
      } else {
        unawaited(openIndex());
      }
    }

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: largeType ? 76 : 64,
        titleSpacing: 4,
        leading: IconButton(
          tooltip: 'Back to inspections',
          onPressed: () => Navigator.maybePop(context),
          icon: const BackButtonIcon(),
        ),
        title: Tooltip(
          message: widget.drawing.name,
          excludeFromSemantics: true,
          child: Text(
            widget.drawing.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        actions: [
          if (namedButtons)
            Tooltip(
              message: wide
                  ? (panelOpen ? 'Hide observations' : 'Show observations')
                  : 'Show observations',
              excludeFromSemantics: true,
              child: TextButton.icon(
                onPressed: notes,
                icon: Icon(
                  showRegister
                      ? Icons.view_sidebar
                      : Icons.format_list_numbered,
                  size: 19,
                ),
                label: Text(observationsLabel),
              ),
            )
          else
            IconButton(
              tooltip: observationsLabel,
              icon: const Icon(Icons.format_list_numbered),
              onPressed: notes,
            ),
          if (namedButtons)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, end: 16),
              child: FilledButton.icon(
                onPressed: pins.isEmpty || editing != null ? null : export,
                icon: const Icon(Icons.ios_share, size: 18),
                label: const Text('Export report'),
              ),
            )
          else
            IconButton(
              tooltip: 'Export report',
              icon: const Icon(Icons.ios_share),
              onPressed: pins.isEmpty || editing != null ? null : export,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            if (openElsewhere)
              Material(
                color: const Color(0xfffff0d6),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: Color(0xff8a4b00),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'This inspection is open in another browser tab. Close the other tab or reload before editing to avoid conflicts.',
                          style: TextStyle(color: ink),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            _UpdateBanner(updater: widget.updater, compact: true),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        Expanded(child: canvas()),
                        drawingTools(showHint: !showRegister && pins.isEmpty),
                      ],
                    ),
                  ),
                  if (showRegister) ...[
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: colors.outlineVariant,
                    ),
                    SizedBox(
                      width: (size.width * .285)
                          .clamp(292.0, largeType ? 410.0 : 360.0)
                          .toDouble(),
                      child: ObservationIndex(
                        inPane: true,
                        pins: pins,
                        selectedId: editing?.id ?? selectedId,
                        searchController: registerSearch,
                        onPlace: total == 0 ? null : placeByPosition,
                        onSelected: selectPin,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Visual-only anchors. Keep the numbered circle centered at the normalized
/// PDF position, independent of selection, zoom or overlap. The hit region
/// beneath this layer and the observation register remain the editable controls.
class DrawingPinMarkers extends StatelessWidget {
  const DrawingPinMarkers({
    super.key,
    required this.pageSize,
    required this.pins,
    required this.selectedId,
  });

  final Size pageSize;
  final List<Pin> pins;
  final String? selectedId;
  static const markerFrame = 40.0;
  static const markerCore = 32.0;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Keep the selected pin readable above neighboring overlapping pins;
          // do not reorder the stored observations or alter their hit targets.
          for (final pin in [
            ...pins.where((p) => p.id != selectedId),
            ...pins.where((p) => p.id == selectedId),
          ])
            Positioned(
              key: ValueKey('drawing-marker-${pin.id}'),
              left: pin.x * pageSize.width - markerFrame / 2,
              top: pin.y * pageSize.height - markerFrame / 2,
              child: SizedBox.square(
                dimension: markerFrame,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (pin.id == selectedId)
                      Container(
                        width: markerFrame,
                        height: markerFrame,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(color: ink, width: 2),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x550d2533),
                              blurRadius: 3,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    Container(
                      width: markerCore,
                      height: markerCore,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: pin.id == selectedId ? ink : blue,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: pin.id == selectedId
                            ? null
                            : const [
                                BoxShadow(
                                  color: Color(0x550d2533),
                                  blurRadius: 3,
                                  offset: Offset(0, 1),
                                ),
                              ],
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${pin.number}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Keyboard alternative to pointing directly at an exact spot on a sheet.
/// These optional positions are normalized in the displayed PDF page, just
/// like a tap. They are not physical dimensions or survey coordinates.
class DrawingPositionDialog extends StatefulWidget {
  const DrawingPositionDialog({super.key, required this.page});
  final int page;
  @override
  State<DrawingPositionDialog> createState() => _PositionDialogState();
}

class _PositionDialogState extends State<DrawingPositionDialog> {
  final form = GlobalKey<FormState>();
  final x = TextEditingController(text: '50');
  final y = TextEditingController(text: '50');

  @override
  void dispose() {
    x.dispose();
    y.dispose();
    super.dispose();
  }

  double? parse(String? raw) =>
      double.tryParse((raw ?? '').trim().replaceAll(',', '.'));
  String? validate(String? raw) {
    final n = parse(raw);
    return n == null || !n.isFinite || n < 0 || n > 100
        ? 'Enter 0 to 100.'
        : null;
  }

  void confirm() {
    if (!form.currentState!.validate()) return;
    Navigator.pop(context, Offset(parse(x.text)! / 100, parse(y.text)! / 100));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Place observation'),
    content: SizedBox(
      width: 320,
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Page ${widget.page} · position from the top-left corner'),
            const SizedBox(height: 16),
            TextFormField(
              controller: x,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textInputAction: TextInputAction.next,
              validator: validate,
              decoration: const InputDecoration(labelText: 'From left (%)'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: y,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textInputAction: TextInputAction.done,
              validator: validate,
              onFieldSubmitted: (_) => confirm(),
              decoration: const InputDecoration(labelText: 'From top (%)'),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: confirm, child: const Text('Continue')),
    ],
  );
}

class DrawingPageDialog extends StatefulWidget {
  const DrawingPageDialog({
    super.key,
    required this.current,
    required this.total,
  });
  final int current;
  final int total;
  @override
  State<DrawingPageDialog> createState() => _PageDialogState();
}

class _PageDialogState extends State<DrawingPageDialog> {
  late final page = TextEditingController(text: '${widget.current}');
  final form = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    page.selection = TextSelection(
      baseOffset: 0,
      extentOffset: page.text.length,
    );
  }

  @override
  void dispose() {
    page.dispose();
    super.dispose();
  }

  void go() {
    if (form.currentState!.validate()) {
      Navigator.pop(context, int.parse(page.text.trim()));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Go to page'),
    content: Form(
      key: form,
      child: TextFormField(
        controller: page,
        autofocus: true,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.go,
        onFieldSubmitted: (_) => go(),
        validator: (v) {
          final n = int.tryParse((v ?? '').trim());
          return n == null || n < 1 || n > widget.total
              ? 'Enter a page from 1 to ${widget.total}.'
              : null;
        },
        decoration: InputDecoration(
          labelText: 'Page number',
          suffixText: 'of ${widget.total}',
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: go, child: const Text('Go to page')),
    ],
  );
}
