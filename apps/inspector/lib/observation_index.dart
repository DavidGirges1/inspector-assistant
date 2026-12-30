import 'package:material_ui/material_ui.dart';

import 'store.dart';

/// A register on expanded windows and a keyboard-aware picker on compact ones.
/// Each row is the same durable observation shown as a pin on the drawing.
class ObservationIndex extends StatefulWidget {
  const ObservationIndex({
    super.key,
    required this.pins,
    this.inPane = false,
    this.onSelected,
    this.onPlace,
    this.selectedId,
    this.searchController,
  });

  final List<Pin> pins;
  final bool inPane;
  final ValueChanged<Pin>? onSelected;
  final VoidCallback? onPlace;
  final String? selectedId;
  final TextEditingController? searchController;

  @override
  State<ObservationIndex> createState() => _ObservationIndexState();
}

class _ObservationIndexState extends State<ObservationIndex> {
  late final TextEditingController _local = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  TextEditingController get _controller => widget.searchController ?? _local;

  @override
  void dispose() {
    _local.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  bool matches(Pin pin, String query) {
    if (query.isEmpty) return true;
    return pin.note.toLowerCase().contains(query) ||
        query == '${pin.number}' ||
        query == '#${pin.number}' ||
        query == 'page ${pin.page}' ||
        (pin.note.isEmpty && 'photos only'.contains(query));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // Reclaim the heading's row when searching above a software keyboard.
    // Keep the search field in the same sliver and do not lose focus or text.
    final keyboardOpen =
        !widget.inPane && MediaQuery.viewInsetsOf(context).bottom > 0;
    // The heading, search and results share a single scroll surface. On a
    // short phone with the IME open the heading scrolls away, rather than
    // squeezing the results into a negative-height Column.
    final body = CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: keyboardOpen && widget.pins.isNotEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    20,
                    widget.inPane ? 20 : 8,
                    12,
                    12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Observations',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -.4,
                            ),
                          ),
                        ),
                      ),
                      if (widget.onPlace != null)
                        IconButton(
                          tooltip: 'Place observation by coordinates',
                          onPressed: widget.onPlace,
                          icon: const Icon(Icons.add_location_alt_outlined),
                        ),
                      if (!widget.inPane)
                        IconButton(
                          tooltip: 'Close list',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.close),
                        ),
                    ],
                  ),
                ),
        ),
        if (widget.pins.isNotEmpty)
          PinnedHeaderSliver(
            child: Material(
              color: colors.surface,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 12),
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _controller,
                  builder: (context, value, _) => TextField(
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.search,
                    controller: _controller,
                    focusNode: _searchFocus,
                    decoration: InputDecoration(
                      labelText: 'Search observations',
                      hintText: 'Note, #pin or page',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: value.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              onPressed: () {
                                _controller.clear();
                                _searchFocus.requestFocus();
                              },
                              icon: const Icon(Icons.close, size: 18),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final query = _controller.text.trim().toLowerCase();
            final filtered =
                widget.pins.where((p) => matches(p, query)).toList()
                  ..sort((a, b) {
                    final page = a.page.compareTo(b.page);
                    return page == 0 ? a.number.compareTo(b.number) : page;
                  });
            if (filtered.isEmpty) {
              final empty = widget.pins.isEmpty;
              return SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 20, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Icon(
                          empty
                              ? Icons.add_location_alt_outlined
                              : Icons.search_off,
                          size: 28,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        empty
                            ? 'No observations yet'
                            : 'No matching observations',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        empty
                            ? 'Tap the drawing to start an observation.'
                            : 'Try a note, “#2” or “page 2”.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (!empty)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            onPressed: () {
                              _controller.clear();
                              _searchFocus.requestFocus();
                            },
                            child: const Text('Clear search'),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            }
            final entries = <Object>[];
            var previousPage = -1;
            for (final pin in filtered) {
              if (pin.page != previousPage) {
                entries.add(pin.page);
                previousPage = pin.page;
              }
              entries.add(pin);
            }
            return SliverList.builder(
              itemCount: entries.length,
              itemBuilder: (ctx, i) {
                final item = entries[i];
                if (item is int) {
                  return Semantics(
                    header: true,
                    child: Container(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        9,
                        20,
                        9,
                      ),
                      color: colors.surfaceContainerLow,
                      child: Text(
                        'Page $item',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  );
                }
                final p = item as Pin;
                final selected = p.id == widget.selectedId;
                final text = p.note.isEmpty ? 'Photos only' : p.note;
                void activate() {
                  if (widget.onSelected != null) {
                    widget.onSelected!(p);
                  } else {
                    Navigator.of(context).pop(p);
                  }
                }

                return Semantics(
                  selected: selected,
                  button: true,
                  label: 'Observation ${p.number}, page ${p.page}. $text',
                  onTap: activate,
                  excludeSemantics: true,
                  child: Material(
                    color: selected ? colors.primaryContainer : colors.surface,
                    child: InkWell(
                      onTap: activate,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 62),
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          16,
                          9,
                          16,
                          9,
                        ),
                        decoration: BoxDecoration(
                          border: BorderDirectional(
                            start: BorderSide(
                              color: selected
                                  ? colors.primary
                                  : Colors.transparent,
                              width: 3,
                            ),
                            bottom: BorderSide(color: colors.outlineVariant),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            _RegisterNumber(
                              number: p.number,
                              selected: selected,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                text,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colors.onSurface,
                                  height: 1.38,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                            if (selected) ...[
                              const SizedBox(width: 6),
                              Icon(
                                Icons.check,
                                size: 18,
                                color: colors.primary,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 18)),
      ],
    );
    if (widget.inPane) return Material(color: colors.surface, child: body);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final limit = constraints.maxHeight * .84;
          var height = limit;
          // Keep the plan in view above a short register. Base the resting
          // extent on all records, not matches: filtering must not move the
          // field under a physical keyboard. Long lists keep the lazy sliver.
          if (!keyboardOpen && widget.pins.length <= 6) {
            final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
            final groups = widget.pins.map((p) => p.page).toSet().length;
            final content = widget.pins.isEmpty
                ? 222.0
                : 156.0 + 38 * groups + 66 * widget.pins.length;
            height = (content * scale.clamp(1.0, 2.5)).clamp(0.0, limit);
          }
          return SizedBox(height: height, child: body);
        },
      ),
    );
  }
}

class _RegisterNumber extends StatelessWidget {
  const _RegisterNumber({required this.number, required this.selected});

  final int number;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final size = MediaQuery.textScalerOf(context)
        .scale(30)
        .clamp(30.0, 52.0)
        .toDouble();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colors.primary : colors.surfaceContainerLow,
        border: Border.all(
          color: selected ? colors.primary : colors.outlineVariant,
        ),
      ),
      padding: const EdgeInsets.all(3),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '$number',
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: selected ? colors.onPrimary : colors.primary,
          ),
        ),
      ),
    );
  }
}
