import 'updater.dart';

AppUpdater createPlatformUpdater() => _StubUpdater();

class _StubUpdater extends AppUpdater {
  @override
  UpdateStatus get status => UpdateStatus.unsupported;
  @override
  bool get offlineReady => true;
  @override
  String get offlineLabel => 'Offline ready (local build)';
  @override
  String get installedVersion => const String.fromEnvironment(
    'INSPECTOR_VERSION',
    defaultValue: '1.0.0+2',
  );
  @override
  String get channel => 'local';
  @override
  String? get availableVersion => null;
  @override
  String? get releaseNotes => null;
  @override
  double? get progress => null;
  @override
  String? get error => null;
  @override
  bool get postponed => false;
  @override
  bool get busy => false;

  @override
  void setBusy(bool value) {}
  @override
  Future<void> initialize() async {}
  @override
  Future<void> checkForUpdates({bool manual = false}) async {}
  @override
  Future<void> downloadUpdate() async {}
  @override
  Future<void> applyUpdate() async {}
  @override
  void postponeUpdate() {}
  @override
  void clearError() {}
}
