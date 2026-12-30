part of 'editor.dart';

/// Keep photo capture tools and their ordered attachments together. Removal
/// lives in the focused viewer rather than under a thumb browsing the strip.
class _PhotoStrip extends StatelessWidget {
  const _PhotoStrip({
    required this.photos,
    required this.enabled,
    required this.camera,
    required this.onAttach,
    required this.onPreview,
  });
  final List<Photo> photos;
  final bool enabled;
  final bool camera;
  final ValueChanged<ImageSource> onAttach;
  final ValueChanged<int> onPreview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = Semantics(
      header: true,
      child: Text(
        photos.isEmpty ? 'Photos' : 'Photos (${photos.length})',
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final tools = Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        if (camera)
          OutlinedButton.icon(
            onPressed: enabled ? () => onAttach(ImageSource.camera) : null,
            icon: const Icon(Icons.photo_camera_outlined, size: 18),
            label: const Text('Camera'),
          ),
        OutlinedButton.icon(
          onPressed: enabled ? () => onAttach(ImageSource.gallery) : null,
          icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
          label: const Text('Add photo'),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            if (c.maxWidth < (camera ? 340 : 225) * scale) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [title, const SizedBox(height: 8), tools],
              );
            }
            return Row(
              children: [
                Expanded(child: title),
                const SizedBox(width: 8),
                tools,
              ],
            );
          },
        ),
        if (photos.isNotEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 94,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: photos.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) => SizedBox(
                width: 112,
                child: Semantics(
                  button: true,
                  label: 'View photo ${i + 1} of ${photos.length}',
                  child: Material(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(
                          photos[i].bytes,
                          cacheWidth: 256,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                          errorBuilder: (_, _, _) => Center(
                            child: Icon(
                              Icons.broken_image_outlined,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        PositionedDirectional(
                          start: 5,
                          bottom: 5,
                          child: ExcludeSemantics(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: const Color(0xff172e3c),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                child: Text(
                                  '${i + 1}',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            onTap: enabled ? () => onPreview(i) : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({
    required this.initialIndex,
    required this.photos,
    required this.pin,
  });
  final int initialIndex;
  final List<Photo> photos;
  final Pin pin;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late int index = widget.initialIndex;
  final _transform = TransformationController();
  final _viewport = GlobalKey();
  static const _maxScale = 6.0;
  int _gestureRevision = 0;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void move(int delta) {
    final next = index + delta;
    if (next < 0 || next >= widget.photos.length) return;
    _transform.value = Matrix4.identity();
    setState(() => index = next);
  }

  void _changeZoom(Matrix4 value) {
    _transform.value = value;
    // Explicit controls also stop any previous gesture's inertial motion.
    setState(() => _gestureRevision++);
  }

  void _fit() => _changeZoom(Matrix4.identity());

  void _zoom(double factor) {
    final render = _viewport.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.hasSize) return;
    final size = render.size;
    final center = size.center(Offset.zero);
    final sceneCenter = _transform.toScene(center);
    final current = _transform.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(1.0, _maxScale).toDouble();
    if (next == current) return;
    if (next == 1) {
      _fit();
      return;
    }
    // Keep the inspected area around the viewport center while clamping pan to
    // the fitted image canvas. This is a view transform only, not image editing.
    final dx = (center.dx - sceneCenter.dx * next)
        .clamp(size.width * (1 - next), 0.0)
        .toDouble();
    final dy = (center.dy - sceneCenter.dy * next)
        .clamp(size.height * (1 - next), 0.0)
        .toDouble();
    _changeZoom(
      Matrix4.identity()
        ..translateByDouble(dx, dy, 0, 1)
        ..scaleByDouble(next, next, next, 1),
    );
  }

  Widget _tool(String label, IconData icon, VoidCallback? action) =>
      SizedBox.square(
        dimension: 48,
        child: IconButton(
          tooltip: label,
          onPressed: action,
          color: Colors.white,
          disabledColor: Colors.white38,
          style: IconButton.styleFrom(
            fixedSize: const Size.square(48),
            padding: EdgeInsets.zero,
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white38,
            overlayColor: Colors.white24,
            visualDensity: VisualDensity.standard,
          ),
          icon: Icon(icon),
        ),
      );

  Widget _reviewControls(
    BuildContext context,
    String title,
    VoidCallback? previous,
    VoidCallback? next,
  ) {
    final theme = Theme.of(context);
    final hasPages = widget.photos.length > 1;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: LayoutBuilder(
        builder: (context, constraints) => Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 2,
          children: [
            SizedBox(
              width: ((hasPages ? 96.0 : 0.0) + 100 * scale)
                  .clamp(0.0, constraints.maxWidth)
                  .toDouble(),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (hasPages)
                    _tool('Previous photo', Icons.chevron_left, previous),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        title,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  if (hasPages) _tool('Next photo', Icons.chevron_right, next),
                ],
              ),
            ),
            ValueListenableBuilder<Matrix4>(
              valueListenable: _transform,
              builder: (context, matrix, _) {
                final current = matrix.getMaxScaleOnAxis();
                return Semantics(
                  container: true,
                  label: 'Photo zoom controls',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _tool(
                        'Zoom out',
                        Icons.zoom_out,
                        current > 1.001 ? () => _zoom(1 / 1.5) : null,
                      ),
                      _tool('Fit photo', Icons.fit_screen_outlined, _fit),
                      _tool(
                        'Zoom in',
                        Icons.zoom_in,
                        current < _maxScale - .001 ? () => _zoom(1.5) : null,
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = widget.photos.length;
    final previous = index > 0 ? () => move(-1) : null;
    final next = index + 1 < count ? () => move(1) : null;
    final title = 'Photo ${index + 1} of $count';
    return Dialog.fullscreen(
      backgroundColor: const Color(0xff101c24),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => move(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => move(1),
          const SingleActivator(LogicalKeyboardKey.equal): () => _zoom(1.5),
          const SingleActivator(LogicalKeyboardKey.equal, shift: true): () =>
              _zoom(1.5),
          const SingleActivator(LogicalKeyboardKey.numpadAdd): () => _zoom(1.5),
          const SingleActivator(LogicalKeyboardKey.minus): () => _zoom(1 / 1.5),
          const SingleActivator(LogicalKeyboardKey.numpadSubtract): () =>
              _zoom(1 / 1.5),
          const SingleActivator(LogicalKeyboardKey.digit0): _fit,
          const SingleActivator(LogicalKeyboardKey.numpad0): _fit,
        },
        child: Focus(
          autofocus: true,
          child: SafeArea(
            child: IconTheme(
              data: const IconThemeData(color: Colors.white),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(
                                  'Observation ${widget.pin.number}',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Text(
                                'Page ${widget.pin.page}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: const Color(0xffc4d0d6),
                                ),
                              ),
                            ],
                          ),
                        ),
                        _tool(
                          'Remove photo ${index + 1}',
                          Icons.delete_outline,
                          () => Navigator.pop(context, index),
                        ),
                        _tool(
                          'Close photo',
                          Icons.close,
                          () => Navigator.pop(context),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ClipRect(
                      key: _viewport,
                      child: InteractiveViewer(
                        key: ValueKey((
                          widget.photos[index].id,
                          _gestureRevision,
                        )),
                        transformationController: _transform,
                        minScale: 1,
                        maxScale: _maxScale,
                        child: Image.memory(
                          widget.photos[index].bytes,
                          width: double.infinity,
                          height: double.infinity,
                          fit: BoxFit.contain,
                          semanticLabel:
                              'Photo ${index + 1} for observation ${widget.pin.number}',
                          errorBuilder: (_, _, _) => const Center(
                            child: Text(
                              'Photo preview unavailable.',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  _reviewControls(context, title, previous, next),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
