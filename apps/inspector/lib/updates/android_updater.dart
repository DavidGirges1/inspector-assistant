import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

import 'private_manifest.dart';
import 'updater.dart';

AppUpdater createPlatformUpdater() => _AndroidUpdater();

/// Compile-time configuration injected by release tooling for the private flavor.
const _manifestUrlConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_MANIFEST_URL',
  defaultValue: '',
);
const _allowedHostConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_ALLOWED_HOST',
  defaultValue: '',
);
const _pinnedPubKeySpkiB64 = String.fromEnvironment(
  'INSPECTOR_UPDATE_PUBKEY_SPKI',
  defaultValue: '',
);
const _pinnedCaPemConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_CA_PEM',
  defaultValue: '',
);
const _pinnedCaPemB64Config = String.fromEnvironment(
  'INSPECTOR_UPDATE_CA_PEM_B64',
  defaultValue: '',
);
const _channelAuthTokenConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_AUTH_TOKEN',
  defaultValue: '',
);

String _resolvePinnedCaPem() {
  if (_pinnedCaPemB64Config.isNotEmpty) {
    return utf8.decode(base64Decode(_pinnedCaPemB64Config.trim()));
  }
  return _pinnedCaPemConfig;
}

class _AndroidUpdater extends AppUpdater with WidgetsBindingObserver {
  static const _method = MethodChannel('inspector_assistant/updater');
  static const _events = EventChannel('inspector_assistant/updater_events');
  static const _throttle = Duration(minutes: 15);

  UpdateStatus _status = UpdateStatus.idle;
  String _installedVersion = const String.fromEnvironment(
    'INSPECTOR_VERSION',
    defaultValue: '1.0.0+2',
  );
  int _installedVersionCode = 1;
  String _packageId = 'com.inspectorassistant.inspector_assistant';
  String _channel = 'android';
  int _sdkInt = 21;
  String _signingCertSha256 = '';
  String? _availableVersion;
  String? _releaseNotes;
  double? _progress;
  String? _error;
  bool _postponed = false;
  bool _busy = false;
  bool _checking = false;
  DateTime? _lastAutoCheck;
  PrivateReleaseManifest? _pendingManifest;
  String? _downloadedApkPath;
  StreamSubscription<dynamic>? _eventSub;

  @override
  UpdateStatus get status => _status;
  @override
  bool get offlineReady => true;
  @override
  String get offlineLabel => 'Offline ready (assets bundled)';
  @override
  String get installedVersion => _installedVersion;
  @override
  String get channel => _channel;
  @override
  String? get availableVersion => _availableVersion;
  @override
  String? get releaseNotes => _releaseNotes;
  @override
  double? get progress => _progress;
  @override
  String? get error => _error;
  @override
  bool get postponed => _postponed;
  @override
  bool get busy => _busy;

  @override
  void setBusy(bool value) => _busy = value;

  @override
  Future<void> initialize() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      _status = UpdateStatus.unsupported;
      notifyListeners();
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    _eventSub = _events.receiveBroadcastStream().listen((event) {
      if (event is Map) {
        final type = event['type'] as String?;
        if (type == 'progress') {
          final done = (event['downloaded'] as num?)?.toDouble() ?? 0;
          final total = (event['total'] as num?)?.toDouble() ?? 0;
          if (total > 0) {
            _progress = (done / total).clamp(0.0, 1.0);
            _status = UpdateStatus.downloading;
            notifyListeners();
          }
        } else if (type == 'play_downloaded') {
          _progress = 1.0;
          _status = UpdateStatus.readyToInstall;
          notifyListeners();
        } else if (type == 'play_failed') {
          _status = UpdateStatus.error;
          _error = 'Play update download failed. Retry when online.';
          notifyListeners();
        }
      }
    }, onError: (_) {});

    try {
      final info = await _method.invokeMapMethod<String, dynamic>(
        'getInstalledInfo',
      );
      if (info != null) {
        _packageId = info['packageId'] as String? ?? _packageId;
        _channel = info['channel'] as String? ?? _channel;
        _installedVersionCode = (info['versionCode'] as num?)?.toInt() ?? 1;
        final vn = info['versionName'] as String?;
        if (vn != null && vn.isNotEmpty) {
          _installedVersion = '$vn+$_installedVersionCode';
        }
        _sdkInt = (info['sdkInt'] as num?)?.toInt() ?? 21;
        _signingCertSha256 = info['signingCertSha256'] as String? ?? '';
      }
    } catch (_) {
      // Never block offline startup if platform channel fails.
    }
    notifyListeners();
    // Non-blocking startup update check.
    unawaited(checkForUpdates(manual: false));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) {
      unawaited(checkForUpdates(manual: false));
    }
  }

  @override
  Future<void> checkForUpdates({bool manual = false}) async {
    if (defaultTargetPlatform != TargetPlatform.android || _checking) return;
    if (!manual && _lastAutoCheck != null) {
      if (DateTime.now().difference(_lastAutoCheck!) < _throttle) return;
    }
    _checking = true;
    if (!manual) _lastAutoCheck = DateTime.now();
    if (manual) {
      _postponed = false;
      _status = UpdateStatus.checking;
      _error = null;
      notifyListeners();
    }
    try {
      if (_channel == 'play') {
        await _checkPlay(manual: manual);
      } else if (_channel == 'private') {
        await _checkPrivate(manual: manual);
      } else {
        _status = UpdateStatus.unsupported;
      }
    } catch (e) {
      if (manual) {
        _status = UpdateStatus.error;
        _error = e is FormatException
            ? e.message
            : 'Update check unavailable. You can continue working offline.';
      }
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  Future<void> _checkPlay({required bool manual}) async {
    final res = await _method.invokeMapMethod<String, dynamic>(
      'playCheckForUpdate',
    );
    if (res == null) {
      if (manual) _status = UpdateStatus.upToDate;
      return;
    }
    final state = res['state'] as String? ?? 'none';
    if (state == 'downloaded') {
      _availableVersion = 'Play update ready';
      _releaseNotes = 'Downloaded via Google Play. Restart when work is saved.';
      _progress = 1.0;
      _status = UpdateStatus.readyToInstall;
    } else if (state == 'available') {
      final code = res['availableVersionCode'];
      _availableVersion = code != null ? 'Build $code' : 'New version';
      _releaseNotes = 'Available through Google Play internal testing.';
      _status = UpdateStatus.available;
    } else {
      if (manual) _status = UpdateStatus.upToDate;
    }
  }

  Future<String> _httpsGetText(Uri uri, {required int maxBytes}) async {
    final allowedHosts = _allowedHosts();
    final initialHost = uri.host.toLowerCase();
    var current = uri;
    for (var hops = 0; hops <= 5; hops++) {
      if (current.scheme != 'https') {
        throw const FormatException('Update channel must use HTTPS.');
      }
      if (!allowedHosts.contains(current.host.toLowerCase())) {
        throw const FormatException('Update host is not in the approved list.');
      }
      final ctx = SecurityContext(withTrustedRoots: true);
      final caPem = _resolvePinnedCaPem();
      if (caPem.isNotEmpty) {
        ctx.setTrustedCertificatesBytes(utf8.encode(caPem));
      }
      final client = HttpClient(context: ctx)
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final req = await client
            .getUrl(current)
            .timeout(const Duration(seconds: 12));
        req.followRedirects = false;
        if (_channelAuthTokenConfig.isNotEmpty &&
            current.host.toLowerCase() == initialHost) {
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $_channelAuthTokenConfig',
          );
        }
        final resp = await req.close().timeout(const Duration(seconds: 15));
        if (resp.statusCode == 301 ||
            resp.statusCode == 302 ||
            resp.statusCode == 303 ||
            resp.statusCode == 307 ||
            resp.statusCode == 308) {
          final location = resp.headers.value(HttpHeaders.locationHeader);
          if (location == null || location.isEmpty) {
            throw HttpException(
              'Update server returned redirect without Location.',
            );
          }
          current = current.resolve(location);
          continue;
        }
        if (resp.statusCode != 200) {
          throw HttpException(
            'Update server returned HTTP ${resp.statusCode}.',
          );
        }
        final bytes = <int>[];
        await for (final chunk in resp.timeout(const Duration(seconds: 15))) {
          bytes.addAll(chunk);
          if (bytes.length > maxBytes) {
            throw const FormatException('Update metadata exceeded safe size.');
          }
        }
        return utf8.decode(bytes);
      } finally {
        client.close(force: true);
      }
    }
    throw const FormatException('Update channel exceeded redirect limit.');
  }

  Set<String> _allowedHosts() => {
    for (final h in _allowedHostConfig.split(','))
      if (h.trim().isNotEmpty) h.trim().toLowerCase(),
  };

  Future<void> _checkPrivate({required bool manual}) async {
    if (_manifestUrlConfig.isEmpty || _pinnedPubKeySpkiB64.isEmpty) {
      if (manual) {
        _status = UpdateStatus.error;
        _error = 'Private update channel is not configured for this build.';
      }
      return;
    }
    final connected =
        await _method.invokeMethod<bool>('isNetworkConnected') ?? false;
    if (!connected) {
      if (manual) {
        _status = UpdateStatus.error;
        _error = 'Offline — reconnect to check for updates.';
      }
      return;
    }
    final manifestUri = Uri.parse(_manifestUrlConfig);
    final sigUri = manifestUri.replace(path: '${manifestUri.path}.sig');
    final rawJson = await _httpsGetText(manifestUri, maxBytes: 64 * 1024);
    final rawSig = (await _httpsGetText(sigUri, maxBytes: 4096)).trim();

    final verified = await _method.invokeMethod<bool>('verifySignature', {
      'payload': Uint8List.fromList(utf8.encode(rawJson)),
      'signatureBase64': rawSig,
      'publicKeySpkiBase64': _pinnedPubKeySpkiB64,
    });
    if (verified != true) {
      throw const FormatException(
        'Update manifest signature check failed. Update rejected.',
      );
    }

    final dynamic decoded = jsonDecode(rawJson);
    if (decoded is Map<String, dynamic> &&
        decoded['versionCode'] is int &&
        (decoded['versionCode'] as int) == _installedVersionCode &&
        decoded['packageId'] == _packageId &&
        decoded['channel'] == _channel) {
      _pendingManifest = null;
      _status = UpdateStatus.upToDate;
      return;
    }

    final manifest = PrivateReleaseManifest.parseAndValidate(
      rawJson: rawJson,
      expectedPackageId: _packageId,
      expectedChannel: _channel,
      installedVersionCode: _installedVersionCode,
      deviceAndroidSdk: _sdkInt,
      expectedSigningCertSha256: _signingCertSha256,
      allowedHosts: _allowedHosts(),
    );
    _pendingManifest = manifest;
    _availableVersion = '${manifest.versionName}+${manifest.versionCode}';
    _releaseNotes = manifest.releaseNotes.isEmpty
        ? 'Verified release ready to download.'
        : manifest.releaseNotes;
    if (_downloadedApkPath == null) {
      _status = UpdateStatus.available;
    }
  }

  @override
  Future<void> downloadUpdate() async {
    _error = null;
    if (_channel == 'play') {
      _status = UpdateStatus.downloading;
      _progress = null;
      notifyListeners();
      try {
        final started =
            await _method.invokeMethod<bool>('playStartFlexibleUpdate') ??
            false;
        if (!started) {
          _status = UpdateStatus.available;
          _error = 'Google Play update could not start right now.';
        }
      } catch (_) {
        _status = UpdateStatus.error;
        _error = 'Google Play update could not start. Retry when online.';
      }
      notifyListeners();
      return;
    }

    final manifest = _pendingManifest;
    if (manifest == null) return;
    _status = UpdateStatus.downloading;
    _progress = 0;
    notifyListeners();
    try {
      final path = await _method.invokeMethod<String>('downloadAndVerifyApk', {
        'url': manifest.apkUrl.toString(),
        'authToken': _channelAuthTokenConfig,
        'expectedBytes': manifest.byteLength,
        'expectedSha256': manifest.sha256,
        'expectedPackageId': _packageId,
        'expectedVersionCode': manifest.versionCode,
        'expectedSigningCertSha256': manifest.signingCertSha256,
        'pinnedCaPem': _resolvePinnedCaPem(),
        'allowedHosts': _allowedHosts().toList(),
      });
      if (path == null || path.isEmpty) {
        throw const FormatException('Download did not produce a verified APK.');
      }
      _downloadedApkPath = path;
      _progress = 1.0;
      _status = UpdateStatus.readyToInstall;
    } on PlatformException catch (e) {
      _status = UpdateStatus.error;
      _error = e.message ?? 'Download failed. Your current app is unchanged.';
    } catch (e) {
      _status = UpdateStatus.error;
      _error = e is FormatException
          ? e.message
          : 'Download failed. Your current app is unchanged.';
    }
    notifyListeners();
  }

  @override
  Future<void> applyUpdate() async {
    if (_busy) {
      _error = 'Save or close your active edit before installing the update.';
      notifyListeners();
      return;
    }
    if (_channel == 'play') {
      try {
        await _method.invokeMethod<void>('playCompleteUpdate');
      } catch (_) {
        _error = 'Could not restart to apply the Play update.';
        notifyListeners();
      }
      return;
    }
    final path = _downloadedApkPath;
    if (path == null) return;
    try {
      final canInstall =
          await _method.invokeMethod<bool>('canRequestPackageInstalls') ?? true;
      if (!canInstall) {
        await _method.invokeMethod<void>('openUnknownAppSourcesSettings');
        _error = 'Allow installs from Inspector Assistant in Android settings, then tap Install update again.';
        notifyListeners();
        return;
      }
      await _method.invokeMethod<void>('launchInstaller', {'filePath': path});
    } on PlatformException catch (e) {
      _error = e.message ?? 'Installer could not be opened.';
      notifyListeners();
    }
  }

  @override
  void postponeUpdate() {
    _postponed = true;
    notifyListeners();
  }

  @override
  void clearError() {
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _eventSub?.cancel();
    super.dispose();
  }
}
