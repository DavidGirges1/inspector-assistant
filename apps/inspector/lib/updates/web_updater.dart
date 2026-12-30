import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'updater.dart';

@JS('__inspectorShell')
external _InspectorShellBridge? get _bridge;

@JS()
extension type _InspectorShellBridge(JSObject _) implements JSObject {
  external JSObject getState();
  external JSPromise<JSObject> checkForUpdates(bool manual);
  external void applyUpdate();
  external void setBusy(bool busy);
  external void setPostponed(bool postponed);
}

AppUpdater createPlatformUpdater() => _WebUpdater();

class _WebUpdater extends AppUpdater {
  UpdateStatus _status = UpdateStatus.idle;
  bool _offlineReady = false;
  String _installedVersion = const String.fromEnvironment('INSPECTOR_VERSION');
  String _shellHash = '';
  String? _availableVersion;
  String? _error;
  bool _postponed = false;
  bool _busy = false;
  JSFunction? _listener;

  @override
  UpdateStatus get status => _status;
  @override
  bool get offlineReady => _offlineReady;
  @override
  String get offlineLabel {
    if (_offlineReady) return 'Offline ready';
    if (_status == UpdateStatus.downloading) return 'Caching offline shell…';
    return 'Online only (caching needed)';
  }

  @override
  String get installedVersion => _installedVersion.isEmpty || _shellHash.isEmpty
      ? _installedVersion
      : '$_installedVersion (${_shellHash.substring(0, _shellHash.length < 8 ? _shellHash.length : 8)})';
  @override
  String get channel => 'web';
  @override
  String? get availableVersion => _availableVersion;
  @override
  String? get releaseNotes => _availableVersion == null
      ? null
      : 'Close every Inspector tab or window, then reopen to update.';
  @override
  double? get progress => null;
  @override
  String? get error => _error;
  @override
  bool get postponed => _postponed;
  @override
  bool get busy => _busy;

  void _syncFromBridge(JSAny? raw) {
    final map = raw?.dartify();
    if (map is! Map) return;
    final state = map['state'] as String? ?? 'unsupported';
    _offlineReady = map['offlineReady'] == true;
    final appVer = map['appVersion'] as String?;
    if (appVer != null && appVer.isNotEmpty) _installedVersion = appVer;
    final hash = map['version'] as String?;
    if (hash != null && hash.isNotEmpty) _shellHash = hash;
    final waitingVer = map['waitingAppVersion'] as String?;
    final waitingHash = map['waitingVersion'] as String?;
    _availableVersion = (waitingVer != null && waitingVer.isNotEmpty)
        ? waitingVer
        : (waitingHash != null && waitingHash.length >= 8
              ? waitingHash.substring(0, 8)
              : null);
    _error = map['error'] as String?;
    _postponed = map['postponed'] == true;
    switch (state) {
      case 'unsupported':
        _status = UpdateStatus.unsupported;
      case 'checking':
        _status = UpdateStatus.checking;
      case 'installing':
      case 'update-downloading':
        _status = UpdateStatus.downloading;
      case 'update-ready':
        _status = UpdateStatus.readyToInstall;
      case 'error':
        _status = UpdateStatus.error;
      case 'ready':
        _status = UpdateStatus.upToDate;
      default:
        _status = UpdateStatus.idle;
    }
    notifyListeners();
  }

  @override
  Future<void> initialize() async {
    final listener = ((web.Event event) {
      if (event.isA<web.CustomEvent>()) {
        _syncFromBridge((event as web.CustomEvent).detail);
      }
    }).toJS;
    _listener = listener;
    web.window.addEventListener('inspector-shell-state', listener);
    final b = _bridge;
    if (b == null) {
      _status = UpdateStatus.unsupported;
      _offlineReady = false;
      notifyListeners();
      return;
    }
    try {
      _syncFromBridge(b.getState());
    } catch (_) {}
  }

  @override
  void setBusy(bool value) {
    if (_busy == value) return;
    _busy = value;
    try {
      _bridge?.setBusy(value);
    } catch (_) {}
    notifyListeners();
  }

  @override
  Future<void> checkForUpdates({bool manual = false}) async {
    final b = _bridge;
    if (b == null) {
      _status = UpdateStatus.unsupported;
      _error = 'Offline updates require the sealed web release.';
      notifyListeners();
      return;
    }
    _status = UpdateStatus.checking;
    _error = null;
    if (manual) _postponed = false;
    notifyListeners();
    try {
      final res = await b.checkForUpdates(manual).toDart;
      _syncFromBridge(res);
    } catch (_) {
      _status = UpdateStatus.error;
      _error = 'Could not check for updates while offline.';
      notifyListeners();
    }
  }

  @override
  Future<void> downloadUpdate() async {
    await checkForUpdates(manual: true);
  }

  @override
  Future<void> applyUpdate() async {
    if (_busy) {
      _error = 'Finish or save your current work before restarting.';
      notifyListeners();
      return;
    }
    try {
      _bridge?.applyUpdate();
    } catch (_) {
      _error = 'Could not activate the update right now.';
      notifyListeners();
    }
  }

  @override
  void postponeUpdate() {
    _postponed = true;
    try {
      _bridge?.setPostponed(true);
    } catch (_) {}
    notifyListeners();
  }

  @override
  void clearError() {
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    final l = _listener;
    if (l != null) {
      web.window.removeEventListener('inspector-shell-state', l);
    }
    super.dispose();
  }
}
