import 'package:flutter/foundation.dart';

import 'updater_impl_stub.dart'
    if (dart.library.js_interop) 'web_updater.dart'
    if (dart.library.io) 'android_updater.dart';

enum UpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  error,
  unsupported,
}

abstract class AppUpdater extends ChangeNotifier {
  static AppUpdater create() => createPlatformUpdater();

  UpdateStatus get status;
  bool get offlineReady;
  String get offlineLabel;
  String get installedVersion;
  String get channel;
  String? get availableVersion;
  String? get releaseNotes;
  double? get progress;
  String? get error;
  bool get postponed;
  bool get busy;
  bool get applying => false;

  void setBusy(bool value);
  Future<void> initialize();
  Future<void> checkForUpdates({bool manual = false});
  Future<void> downloadUpdate();
  Future<void> applyUpdate();
  void postponeUpdate();
  void clearError();
}
