part of 'main.dart';

class Library extends StatefulWidget {
  const Library({
    super.key,
    required this.store,
    required this.updater,
    required this.tabGuard,
  });
  final SiteStore store;
  final AppUpdater updater;
  final TabGuard tabGuard;
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  late Future<List<DrawingEntry>> documents = widget.store.libraryEntries();
  EditorDraft? recoverableDraft;
  bool _busy = false;
  bool get busy => _busy || widget.updater.applying;
  set busy(bool value) => _busy = value;
  late bool _installerPreparing;
  bool _awaitingDecision = false;
  final TextEditingController _search = TextEditingController();
  _RegisterOrder _order = _RegisterOrder.newest;

  @override
  void dispose() {
    widget.updater.removeListener(_installerChanged);
    _search.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _installerPreparing = widget.updater.applying;
    widget.updater.addListener(_installerChanged);
    unawaited(_checkRecovery());
  }

  @override
  void didUpdateWidget(covariant Library oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updater != widget.updater) {
      oldWidget.updater.removeListener(_installerChanged);
      _installerPreparing = widget.updater.applying;
      widget.updater.addListener(_installerChanged);
    }
  }

  // Do not rebuild the register (and its search/focus state) for every
  // download tick. Only native installer preparation disables new operations.
  void _installerChanged() {
    final next = widget.updater.applying;
    if (mounted && next != _installerPreparing) {
      setState(() => _installerPreparing = next);
    }
  }

  Future<void> _checkRecovery() async {
    try {
      // Recover Android camera photos if the OS terminated the activity.
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final pending = await widget.store.latestEditorDraft(
          awaitingCameraOnly: true,
        );
        if (pending != null) {
          final response = await ImagePicker().retrieveLostData();
          if (!response.isEmpty && response.file != null) {
            final bytes = await response.file!.readAsBytes();
            final pin = (
              id: pending.pinId,
              number: pending.number,
              page: pending.page,
              x: pending.x,
              y: pending.y,
              note: pending.note,
            );
            await widget.store.saveWithPhoto(
              pending.drawing,
              pin,
              pending.note,
              (id: const Uuid().v4(), bytes: bytes),
            );
            await widget.store.clearEditorDraft(pending.id);
            if (mounted) {
              setState(() => documents = widget.store.libraryEntries());
              notify(
                'Recovered camera photo for Observation ${pending.number}.',
              );
            }
            return;
          }
        }
      }
      final draft = await widget.store.latestEditorDraft();
      if (mounted && draft != null) {
        setState(() => recoverableDraft = draft);
      }
    } catch (_) {
      // Recovery check must never block opening saved inspections.
    }
  }

  Future<void> _resumeDraft(EditorDraft draft) async {
    if (busy) return;
    setState(() => busy = true);
    widget.updater.setBusy(true);
    widget.tabGuard.setBusy(true);
    try {
      final list = await widget.store.drawings();
      final matches = list.where((d) => d.id == draft.drawing).toList();
      if (matches.isEmpty) {
        await widget.store.clearEditorDraft(draft.id);
        if (mounted) setState(() => recoverableDraft = null);
        return;
      }
      final drawing = matches.first;
      final bytes = await widget.store.pdf(drawing.id);
      final pins = await widget.store.pins(drawing.id);
      if (!mounted) return;
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DrawingView(
            drawing: drawing,
            bytes: bytes,
            store: widget.store,
            initial: pins,
            updater: widget.updater,
            tabGuard: widget.tabGuard,
            initialDraft: draft,
          ),
        ),
      );
      if (mounted) {
        final next = await widget.store.latestEditorDraft();
        if (!mounted) return;
        setState(() {
          recoverableDraft = next;
          documents = widget.store.libraryEntries();
        });
      }
    } catch (_) {
      notify('Could not resume draft. Your saved notes are unchanged.');
    } finally {
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> open({Drawing? selected, bool sample = false}) async {
    if (busy) return;
    setState(() => busy = true);
    widget.updater.setBusy(true);
    widget.tabGuard.setBusy(true);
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
        bytes = kIsWeb
            ? await readWebFieldFile(
                kind: 'This PDF',
                length: f.length,
                read: f.readAsBytes,
              )
            : await f.readAsBytes();
        if (!String.fromCharCodes(bytes.take(1024)).contains('%PDF-')) {
          throw const FormatException();
        }
        await countPages(bytes);
        drawing = await widget.store.importPdf(f.name, bytes);
      }
      final pins = await widget.store.pins(drawing.id);
      if (!mounted) return;
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DrawingView(
            drawing: drawing,
            bytes: bytes,
            store: widget.store,
            initial: pins,
            updater: widget.updater,
            tabGuard: widget.tabGuard,
          ),
        ),
      );
    } on FieldFileTooLarge catch (error) {
      notify(error.message);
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
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      if (mounted) {
        var next = recoverableDraft;
        try {
          next = await widget.store.latestEditorDraft();
        } catch (_) {
          // A full or unavailable store can also fail this secondary read.
          // Keep the existing recovery hint and let the engineer retry.
        }
        if (mounted) {
          setState(() {
            busy = false;
            recoverableDraft = next;
            documents = widget.store.libraryEntries();
          });
        }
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
    widget.updater.setBusy(true);
    widget.tabGuard.setBusy(true);
    try {
      if (entry == null) {
        const backup = XTypeGroup(
          label: 'Inspector backup',
          extensions: ['iab'],
          mimeTypes: ['application/octet-stream'],
          uniformTypeIdentifiers: ['public.data'],
        );
        final file = kIsWeb
            ? await openFile()
            : await openFile(acceptedTypeGroups: [backup]);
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
      setState(() => _awaitingDecision = true);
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
              onPressed: () {
                if (kIsWeb && !delete) {
                  // Keep the handoff to Files in the user's tap, not after the
                  // dialog is dismissed. The bytes were prepared before it opened.
                  try {
                    requestBrowserDownload(
                      'inspection-${DateTime.now().millisecondsSinceEpoch}.iab',
                      MimeType.other.type,
                      data!,
                    );
                  } catch (_) {
                    Navigator.pop(context, false);
                    notify(
                      'Download could not start. Your draft is unchanged.',
                    );
                    return;
                  }
                }
                Navigator.pop(context, true);
              },
              child: Text(delete ? 'Delete draft' : 'Save backup'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _awaitingDecision = false);
      if (delete) {
        await widget.store.deleteDrawing(drawing.id);
        if (mounted && recoverableDraft?.drawing == drawing.id) {
          setState(() => recoverableDraft = null);
        }
        notify('Draft deleted from this device.');
      } else if (kIsWeb) {
        notify('Backup download requested. Check your downloads.');
      } else {
        final result = await FileSaver.instance.saveAs(
          name: 'inspection-${DateTime.now().millisecondsSinceEpoch}',
          bytes: data!,
          fileExtension: 'iab',
          mimeType: MimeType.other,
        );
        if (result != null) {
          notify('Backup saved.');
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
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      if (mounted) {
        setState(() {
          busy = false;
          _awaitingDecision = false;
          documents = widget.store.libraryEntries();
        });
      }
    }
  }

  String _reference(Drawing drawing) {
    if (drawing.id == SiteStore.sampleId) return 'Sample drawing';
    final length = drawing.id.length < 6 ? drawing.id.length : 6;
    return 'Draft ${drawing.id.substring(0, length).toUpperCase()}';
  }

  String _observations(int count) =>
      '$count ${count == 1 ? 'observation' : 'observations'}';

  String description(DrawingEntry entry) =>
      '${_reference(entry.drawing)} · ${_observations(entry.count)}';

  Future<void> _discardRecovered(EditorDraft draft) async {
    if (busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard recovered edit?'),
        content: Text(
          'Discard the recovered edit for Observation ${draft.number} on page ${draft.page}? Previously saved observations are not affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep edit'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard edit'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || busy) return;
    setState(() => busy = true);
    widget.updater.setBusy(true);
    widget.tabGuard.setBusy(true);
    try {
      await widget.store.clearEditorDraft(draft.id);
      if (mounted) setState(() => recoverableDraft = null);
    } catch (_) {
      notify('Could not discard the recovered edit. Please try again.');
    } finally {
      widget.updater.setBusy(false);
      widget.tabGuard.setBusy(false);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _deviceDetails() => _showUpdateDetails(
    context,
    widget.updater,
    includeStorage: true,
    allowInstall: true,
  );

  Widget _recovered(EditorDraft draft) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.history,
                color: theme.colorScheme.onSecondaryContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Recovered edit · Observation ${draft.number}, page ${draft.page}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
          if (draft.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                draft.note,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: busy ? null : () => _resumeDraft(draft),
                child: const Text('Resume draft'),
              ),
              TextButton(
                onPressed: busy ? null : () => _discardRecovered(draft),
                child: const Text('Discard'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _heading(bool expanded) {
    final theme = Theme.of(context);
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Drawing register',
            style:
                (expanded
                        ? theme.textTheme.headlineLarge
                        : theme.textTheme.headlineMedium)
                    ?.copyWith(
                      color: theme.colorScheme.onSurface,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.6,
                    ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Local drafts only. Use sample files and back up before clearing app data.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.icon(
          onPressed: busy ? null : () => open(),
          icon: const Icon(Icons.upload_file_outlined, size: 20),
          label: const Text('Import PDF'),
        ),
        TextButton.icon(
          onPressed: busy ? null : () => manage(),
          icon: const Icon(Icons.restore, size: 20),
          label: const Text('Restore backup'),
        ),
      ],
    );
    return expanded
        ? Row(
            children: [
              Expanded(child: title),
              const SizedBox(width: 20),
              actions,
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, const SizedBox(height: 14), actions],
          );
  }

  Widget _sampleAction() => TextButton.icon(
    onPressed: busy ? null : () => open(sample: true),
    icon: const Icon(Icons.map_outlined, size: 19),
    label: const Text('Try a sample drawing'),
  );

  Widget _empty(bool roomy) {
    final theme = Theme.of(context);
    final copy = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('No drafts yet', style: theme.textTheme.titleLarge),
        const SizedBox(height: 5),
        Text(
          'Import a drawing, then tap a location to record an observation.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 7),
        _sampleAction(),
      ],
    );
    return Container(
      decoration: _surfaceDecoration(theme),
      padding: EdgeInsets.all(roomy ? 28 : 16),
      child: roomy
          ? Row(
              children: [
                const _PlanIllustration(),
                const SizedBox(width: 24),
                Flexible(child: copy),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _PlanIllustration(),
                const SizedBox(height: 14),
                copy,
              ],
            ),
    );
  }

  BoxDecoration _surfaceDecoration(ThemeData theme) => BoxDecoration(
    borderRadius: BorderRadius.circular(10),
    border: Border.all(color: theme.colorScheme.outlineVariant),
    color: theme.colorScheme.surface,
  );

  Widget _orderControl() => PopupMenuButton<_RegisterOrder>(
    tooltip: 'Sort drawings',
    initialValue: _order,
    icon: const Icon(Icons.sort),
    onSelected: (value) => setState(() => _order = value),
    itemBuilder: (_) => [
      for (final item in _RegisterOrder.values)
        CheckedPopupMenuItem(
          value: item,
          checked: item == _order,
          child: Text(item.label),
        ),
    ],
  );

  Widget _registerTools(
    bool hasMultiple,
    int count,
    bool roomy,
    bool compactStatus,
  ) {
    final theme = Theme.of(context);
    final header = Text(
      'On this device',
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    final tally = Text(
      '$count ${count == 1 ? 'draft' : 'drafts'}',
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final title = Wrap(
      spacing: 10,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Semantics(header: true, child: header),
        if (count > 0) tally,
        if (compactStatus)
          ListenableBuilder(
            listenable: widget.updater,
            builder: (context, _) => Text(
              _UpdatePresentation(widget.updater).deviceLabel,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    if (!hasMultiple) return title;
    final search = TextField(
      key: const ValueKey('register-search'),
      controller: _search,
      onChanged: (_) => setState(() {}),
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        labelText: 'Find a drawing',
        prefixIcon: const Icon(Icons.search, size: 20),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(_search.clear),
              ),
      ),
    );
    if (roomy) {
      return Row(
        children: [
          Expanded(child: title),
          SizedBox(width: 240, child: search),
          const SizedBox(width: 4),
          _orderControl(),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: search),
            const SizedBox(width: 4),
            _orderControl(),
          ],
        ),
      ],
    );
  }

  List<DrawingEntry> _visible(List<DrawingEntry> entries) {
    final query = _search.text.trim().toLowerCase();
    // Always reveal the last remaining drawing if a management action removed
    // the others while a filter was active; its search field is then absent.
    final result = [
      for (final entry in entries)
        if (entries.length < 2 ||
            query.isEmpty ||
            entry.drawing.name.toLowerCase().contains(query) ||
            _reference(entry.drawing).toLowerCase().contains(query))
          entry,
    ];
    if (_order != _RegisterOrder.newest) {
      final position = {
        for (final (index, entry) in entries.indexed) entry.drawing.id: index,
      };
      result.sort((a, b) {
        final order = _order == _RegisterOrder.name
            ? a.drawing.name.toLowerCase().compareTo(
                b.drawing.name.toLowerCase(),
              )
            : b.count.compareTo(a.count);
        return order == 0
            ? position[a.drawing.id]!.compareTo(position[b.drawing.id]!)
            : order;
      });
    }
    return result;
  }

  Widget _registerRow(DrawingEntry entry, bool columns) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = entry.drawing.name;
    final openDrawing = busy ? null : () => open(selected: entry.drawing);
    return Material(
      color: colors.surface,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              enabled: !busy,
              label: '$name, ${description(entry)}',
              onTap: openDrawing,
              excludeSemantics: true,
              child: InkWell(
                onTap: openDrawing,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 68),
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      columns ? 18 : 12,
                      10,
                      4,
                      10,
                    ),
                    child: Row(
                      children: [
                        ExcludeSemantics(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Icon(
                                Icons.description_outlined,
                                size: 22,
                                color: colors.primary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                columns
                                    ? _reference(entry.drawing)
                                    : description(entry),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (columns)
                          SizedBox(
                            width: 116,
                            child: Text(
                              '${entry.count}',
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Draft options',
            enabled: !busy,
            onSelected: (action) =>
                manage(entry: entry, delete: action == 'delete'),
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'backup',
                child: Text('Back up inspection'),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Text(
                  'Delete draft',
                  style: TextStyle(color: colors.error),
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  Widget _columnLabels() {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    );
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(18, 9, 56, 9),
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Expanded(child: Text('Drawing', style: style)),
          SizedBox(width: 116, child: Text('Observations', style: style)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    final desktop = width >= 780 && !largeText;
    final columns = width >= 620 && !largeText;
    final space = width >= 720 ? 32.0 : 16.0;
    return Scaffold(
      appBar: AppBar(
        leading: const ExcludeSemantics(child: Center(child: InspectorMark())),
        title: const Text(
          'Inspector Assistant',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          ListenableBuilder(
            listenable: widget.updater,
            builder: (context, _) {
              final u = widget.updater;
              final status = _UpdatePresentation(u);
              final icon = status.hidden && (status.pending || status.failed)
                  ? Icons.system_update_alt
                  : u.offlineReady
                  ? Icons.offline_pin_outlined
                  : Icons.info_outline;
              return desktop
                  ? Padding(
                      padding: const EdgeInsetsDirectional.only(end: 12),
                      child: TextButton.icon(
                        onPressed: _deviceDetails,
                        style: TextButton.styleFrom(
                          foregroundColor:
                              theme.appBarTheme.foregroundColor ??
                              colors.onSurface,
                        ),
                        icon: Icon(icon, size: 19),
                        label: Text(status.deviceLabel),
                      ),
                    )
                  : IconButton(
                      tooltip: 'Device status: ${status.deviceLabel}',
                      onPressed: _deviceDetails,
                      icon: Icon(icon),
                    );
            },
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: FutureBuilder<List<DrawingEntry>>(
              future: documents,
              builder: (context, snapshot) {
                final entries = snapshot.data ?? const <DrawingEntry>[];
                final showRegister = !snapshot.hasError && snapshot.hasData;
                final visible = showRegister
                    ? _visible(entries)
                    : const <DrawingEntry>[];
                final border = BorderSide(color: colors.outlineVariant);
                return CustomScrollView(
                  key: const PageStorageKey('drawing-register-scroll'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        space,
                        desktop ? 36 : 20,
                        space,
                        0,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (recoverableDraft case final draft?)
                              _recovered(draft),
                            _heading(desktop),
                            const SizedBox(height: 24),
                            _UpdateBanner(updater: widget.updater),
                            if (_busy && !_awaitingDecision)
                              const LinearProgressIndicator(
                                semanticsLabel: 'Working on this device',
                              ),
                            if (showRegister)
                              _registerTools(
                                entries.length >= 2,
                                entries.length,
                                columns,
                                !desktop,
                              ),
                            const SizedBox(height: 10),
                            if (snapshot.hasError)
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: _surfaceDecoration(theme),
                                child: Column(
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
                                ),
                              )
                            else if (!showRegister)
                              const LinearProgressIndicator(
                                semanticsLabel: 'Loading local drawings',
                              )
                            else if (entries.isEmpty)
                              _empty(width >= 540 && !largeText)
                            else if (visible.isEmpty)
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: _surfaceDecoration(theme),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'No matching drawings',
                                      style: theme.textTheme.titleMedium,
                                    ),
                                    TextButton(
                                      onPressed: () => setState(_search.clear),
                                      child: const Text('Clear search'),
                                    ),
                                  ],
                                ),
                              )
                            else if (columns)
                              _columnLabels(),
                          ],
                        ),
                      ),
                    ),
                    if (visible.isNotEmpty)
                      SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: space),
                        sliver: SliverList.builder(
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final first = index == 0;
                            final last = index == visible.length - 1;
                            return Container(
                              decoration: BoxDecoration(
                                color: colors.surface,
                                border: Border(
                                  left: border,
                                  right: border,
                                  top: first && !columns
                                      ? border
                                      : BorderSide.none,
                                  bottom: border,
                                ),
                                borderRadius: BorderRadius.vertical(
                                  top: first && !columns
                                      ? const Radius.circular(9)
                                      : Radius.zero,
                                  bottom: last
                                      ? const Radius.circular(9)
                                      : Radius.zero,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: _registerRow(visible[index], columns),
                            );
                          },
                        ),
                      ),
                    if (showRegister &&
                        entries.isNotEmpty &&
                        !entries.any(
                          (entry) => entry.drawing.id == SiteStore.sampleId,
                        ))
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(space, 8, space, 24),
                        sliver: SliverToBoxAdapter(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: _sampleAction(),
                          ),
                        ),
                      ),
                    const SliverToBoxAdapter(child: SizedBox(height: 20)),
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

enum _RegisterOrder {
  newest('Newest import'),
  name('Drawing name'),
  observations('Most observations');

  const _RegisterOrder(this.label);
  final String label;
}

/// A schematic, not a thumbnail of an engineer's private PDF. It makes the
/// empty-state interaction (a numbered point on the sheet) recognizable.
class _PlanIllustration extends StatelessWidget {
  const _PlanIllustration();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox(
        width: 100,
        height: 78,
        child: CustomPaint(painter: _PlanIllustrationPainter(colors)),
      ),
    );
  }
}

class _PlanIllustrationPainter extends CustomPainter {
  const _PlanIllustrationPainter(this.colors);
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 100;
    canvas.save();
    canvas.scale(s);
    final page = RRect.fromRectAndRadius(
      const Rect.fromLTWH(1, 1, 95, 74),
      const Radius.circular(4),
    );
    canvas.drawRRect(page, Paint()..color = colors.surfaceContainerLow);
    final outline = Paint()
      ..color = colors.outline
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRRect(page, outline);
    final wall = Paint()
      ..color = colors.onSurfaceVariant
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawPath(
      Path()
        ..moveTo(12, 13)
        ..lineTo(75, 13)
        ..lineTo(75, 58)
        ..lineTo(12, 58)
        ..close()
        ..moveTo(42, 13)
        ..lineTo(42, 29)
        ..moveTo(42, 40)
        ..lineTo(42, 58)
        ..moveTo(42, 38)
        ..lineTo(75, 38),
      wall,
    );
    canvas.drawLine(const Offset(12, 65), const Offset(39, 65), outline);
    canvas.drawLine(const Offset(56, 65), const Offset(83, 65), outline);
    canvas.drawCircle(
      const Offset(66, 37),
      10,
      Paint()..color = colors.primary,
    );
    final number = TextPainter(
      text: TextSpan(
        text: '1',
        style: TextStyle(
          color: colors.onPrimary,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    number.paint(canvas, Offset(66 - number.width / 2, 37 - number.height / 2));
    number.dispose();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PlanIllustrationPainter oldDelegate) =>
      oldDelegate.colors != colors;
}
