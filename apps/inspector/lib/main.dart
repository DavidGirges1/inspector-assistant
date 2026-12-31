import 'dart:async';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:uuid/uuid.dart';

import 'backup.dart';
import 'editor.dart';
import 'field_file_limits.dart';
import 'inspection_theme.dart';
import 'local_files_stub.dart'
    if (dart.library.js_interop) 'local_files_web.dart';
import 'observation_index.dart';
import 'report/inspection_report.dart';
import 'store.dart';
import 'tab_guard.dart';
import 'updates/updater.dart';

part 'library_screen.dart';
part 'drawing_screen.dart';
part 'browser_storage_status.dart';

const ink = FieldColors.ink;
const blue = FieldColors.accent;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(InspectorApp(store: SiteStore.local()));
}

class InspectorApp extends StatefulWidget {
  const InspectorApp({super.key, required this.store, this.updater});
  final SiteStore store;
  final AppUpdater? updater;

  @override
  State<InspectorApp> createState() => _InspectorAppState();
}

class _InspectorAppState extends State<InspectorApp> {
  late final AppUpdater updater = widget.updater ?? AppUpdater.create();
  late final TabGuard tabGuard = TabGuard();

  @override
  void initState() {
    super.initState();
    unawaited(updater.initialize());
  }

  @override
  void dispose() {
    if (widget.updater == null) updater.dispose();
    tabGuard.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Inspector Assistant',
    debugShowCheckedModeBanner: false,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: inspectionTheme(),
    home: Library(store: widget.store, updater: updater, tabGuard: tabGuard),
  );
}

// Presentation derives from the updater's actual platform state, not an
// assumed network connection. An installed web shell is not proof that a newer
// release does not exist.
class _UpdatePresentation {
  const _UpdatePresentation(this.updater);
  final AppUpdater updater;

  bool get web => updater.channel == 'web';
  bool get firstCache =>
      web &&
      !updater.offlineReady &&
      updater.status == UpdateStatus.downloading;
  bool get download => updater.status == UpdateStatus.downloading;
  bool get ready => updater.status == UpdateStatus.readyToInstall;
  bool get available => updater.status == UpdateStatus.available;
  bool get failed => updater.status == UpdateStatus.error;
  bool get checking => updater.status == UpdateStatus.checking;
  bool get unsupported => updater.status == UpdateStatus.unsupported;
  bool get pending => download || ready || available;
  bool get needsCache => web && !updater.offlineReady;
  bool get applying => updater.applying;
  bool get blocked => updater.busy || applying;
  bool get laterAllowed => !needsCache && !applying && (pending || failed);
  bool get hidden => updater.postponed && !needsCache;
  String? get error {
    final message = updater.error?.trim();
    return message == null || message.isEmpty ? null : message;
  }

  bool get visible =>
      applying || (!hidden && (pending || failed || error != null));
  bool get canCheck => !checking && !download && !unsupported && !blocked;
  double? get progress {
    final value = updater.progress;
    return value != null && value.isFinite && value >= 0 && value <= 1
        ? value
        : null;
  }

  String get offlineLabel => web && unsupported && !updater.offlineReady
      ? 'Offline access unavailable'
      : updater.offlineLabel;

  String get statusTitle {
    if (applying) return 'Preparing installer';
    if (firstCache) return 'Preparing offline access';
    switch (updater.status) {
      case UpdateStatus.idle:
        return 'No update result yet';
      case UpdateStatus.checking:
        return 'Checking for updates';
      case UpdateStatus.upToDate:
        return web ? 'Installed release ready' : 'Up to date';
      case UpdateStatus.available:
        return 'Update available';
      case UpdateStatus.downloading:
        return 'Downloading update';
      case UpdateStatus.readyToInstall:
        return 'Update ready';
      case UpdateStatus.error:
        return needsCache ? 'Offline access not ready' : 'Update interrupted';
      case UpdateStatus.unsupported:
        return 'Updates unavailable in this build';
    }
  }

  String get deviceLabel => hidden && (pending || failed)
      ? '$offlineLabel · Update postponed'
      : offlineLabel;

  String? get guidance {
    if (applying) return 'Keep Inspector open while the installer is prepared.';
    if (firstCache) return 'Keep Inspector open until offline access is ready.';
    if (ready && web) {
      return 'Finish your work. Close every Inspector tab or window, then reopen. '
          'Saved drafts stay on this device.';
    }
    if ((ready || available) && blocked) {
      return 'Finish or save your current work before continuing.';
    }
    if (failed && error == null) {
      return needsCache
          ? 'Reconnect and prepare offline access before using Inspector away from a connection.'
          : 'The current installed version is unchanged. Try checking again.';
    }
    return null;
  }

  IconData get icon => failed || error != null
      ? Icons.info_outline
      : ready
      ? Icons.system_update_alt
      : Icons.download_outlined;

  // A web update is installed by the browser only after every old client has
  // closed. There is deliberately no action that promises an immediate restart.
  Widget? action({bool allowInstall = true}) {
    if (ready && !web && allowInstall && !applying) {
      return TextButton(
        onPressed: blocked ? null : updater.applyUpdate,
        child: Text(updater.busy ? 'Save edits first' : 'Install update'),
      );
    }
    if (available) {
      return TextButton(
        onPressed: blocked ? null : updater.downloadUpdate,
        child: const Text('Download update'),
      );
    }
    if (failed) {
      return TextButton(
        onPressed: canCheck
            ? () => updater.checkForUpdates(manual: true)
            : null,
        child: const Text('Retry'),
      );
    }
    return null;
  }
}

Future<void> _showUpdateDetails(
  BuildContext context,
  AppUpdater updater, {
  bool includeStorage = false,
  bool allowInstall = false,
}) => showDialog<void>(
  context: context,
  builder: (dialogContext) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final state = _UpdatePresentation(updater);
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final version = updater.installedVersion.trim();
      final offeredVersion = updater.availableVersion?.trim();
      final notes = updater.releaseNotes?.trim();
      final action = state.action(allowInstall: allowInstall);
      return AlertDialog(
        title: const Text('Device status'),
        scrollable: true,
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    updater.offlineReady
                        ? Icons.offline_pin_outlined
                        : Icons.info_outline,
                    size: 21,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      state.offlineLabel,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
              if (includeStorage) ...[
                const SizedBox(height: 12),
                const Text(
                  'Drawings and observations stay on this device. Clearing app '
                  'or browser data removes them. Save a .iab backup to keep a '
                  'restorable copy.',
                ),
                if (kIsWeb) const BrowserStorageStatus(),
                const Divider(height: 32),
              ] else
                const SizedBox(height: 16),
              Text(
                version.isEmpty
                    ? 'Version unavailable'
                    : 'Installed version: $version',
              ),
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  state.statusTitle,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              if (state.hidden && (state.pending || state.failed))
                const Text('Postponed for this session.'),
              if (state.pending &&
                  offeredVersion != null &&
                  offeredVersion.isNotEmpty)
                Text('Release: $offeredVersion'),
              if (state.guidance case final guidance?) ...[
                const SizedBox(height: 6),
                Text(guidance),
              ],
              if (state.ready && !state.web && !allowInstall)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'Return to the drawing register to install the update.',
                  ),
                ),
              if (state.error case final error?) ...[
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
              ],
              if (state.download || state.checking || state.applying) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: state.download ? state.progress : null,
                  semanticsLabel: state.statusTitle,
                ),
              ],
              if (!state.web &&
                  state.pending &&
                  notes != null &&
                  notes.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(notes, style: theme.textTheme.bodySmall),
              ],
              // Put actions in the scrollable body so 200% text does not turn
              // the dialog footer into an inaccessible stack of tall buttons.
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ?action,
                  if (!state.failed && !state.unsupported)
                    TextButton.icon(
                      onPressed: state.canCheck
                          ? () => updater.checkForUpdates(manual: true)
                          : null,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Check for updates'),
                    ),
                  if (state.laterAllowed && !state.hidden)
                    TextButton(
                      onPressed: () {
                        updater.postponeUpdate();
                        Navigator.pop(dialogContext);
                      },
                      child: Text(state.download ? 'Hide progress' : 'Later'),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      );
    },
  ),
);

class _UpdateBanner extends StatelessWidget {
  const _UpdateBanner({required this.updater, this.compact = false});
  final AppUpdater updater;
  final bool compact;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final state = _UpdatePresentation(updater);
      // An update must not change the plan viewport underneath a note editor,
      // a report sheet or another modal work operation. Its status persists
      // when the user returns to the drawing.
      if (!state.visible || (compact && updater.busy)) {
        return const SizedBox.shrink();
      }
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final error = state.error;
      final guidance = compact && state.ready && state.web
          ? 'Close every Inspector tab or window, then reopen.'
          : state.guidance;
      final action = state.action();
      final title = state.statusTitle;
      final heading = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(state.icon, size: 20, color: colors.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                ),
                if (guidance != null)
                  Text(guidance, style: theme.textTheme.bodySmall),
                if (!compact && error != null) ...[
                  const SizedBox(height: 4),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      error,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                ],
                if (compact && error != null)
                  Text('See update details.', style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          if (compact)
            IconButton(
              tooltip: 'Update details',
              onPressed: () => _showUpdateDetails(context, updater),
              icon: const Icon(Icons.info_outline),
            ),
        ],
      );
      final controls = !compact && (action != null || state.laterAllowed)
          ? Wrap(
              alignment: WrapAlignment.end,
              spacing: 4,
              children: [
                ?action,
                if (state.laterAllowed)
                  TextButton(
                    onPressed: updater.postponeUpdate,
                    child: Text(state.download ? 'Hide progress' : 'Later'),
                  ),
              ],
            )
          : null;
      return Padding(
        padding: EdgeInsets.only(bottom: compact ? 0 : 16),
        child: Material(
          color: colors.primaryContainer,
          borderRadius: BorderRadius.circular(compact ? 0 : 8),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 16,
              vertical: compact ? 6 : 10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                LayoutBuilder(
                  builder: (context, box) {
                    if (controls == null) return heading;
                    final roomy =
                        box.maxWidth >= 620 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 18;
                    if (roomy) {
                      return Row(
                        children: [
                          Expanded(child: heading),
                          const SizedBox(width: 12),
                          controls,
                        ],
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [heading, controls],
                    );
                  },
                ),
                if (state.download || state.applying) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: state.download ? state.progress : null,
                    semanticsLabel: title,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
