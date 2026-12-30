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

AppUpdater createPlatformUpdater() => AndroidUpdater();

// These values are fixed by release tooling, not editable in the app.
const _manifestUrlConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_MANIFEST_URL',
);
const _allowedHostConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_ALLOWED_HOST',
);
const _pinnedPubKeySpkiB64 = String.fromEnvironment(
  'INSPECTOR_UPDATE_PUBKEY_SPKI',
);
const _pinnedCaPemConfig = String.fromEnvironment('INSPECTOR_UPDATE_CA_PEM');
const _pinnedCaPemB64Config = String.fromEnvironment(
  'INSPECTOR_UPDATE_CA_PEM_B64',
);
const _channelAuthTokenConfig = String.fromEnvironment(
  'INSPECTOR_UPDATE_AUTH_TOKEN',
);

String _resolvePinnedCaPem() => _pinnedCaPemB64Config.isEmpty
    ? _pinnedCaPemConfig
    : utf8.decode(base64Decode(_pinnedCaPemB64Config.trim()));

/// The optional metadata transport is used by isolated Android contract tests;
/// the application factory always uses the compile-time signed release channel.
class AndroidUpdater extends AppUpdater with WidgetsBindingObserver {
  AndroidUpdater({
    this.manifestUrl = _manifestUrlConfig,
    this.publicKeySpki = _pinnedPubKeySpkiB64,
    String allowedHosts = _allowedHostConfig,
    this.readMetadata,
    DateTime Function()? clock,
  }) : _hosts = {
         for (final host in allowedHosts.split(','))
           if (host.trim().isNotEmpty) host.trim().toLowerCase(),
       },
       _clock = clock ?? DateTime.now;

  static const _method = MethodChannel('inspector_assistant/updater');
  static const _events = EventChannel('inspector_assistant/updater_events');
  static const _throttle = Duration(minutes: 15);
  final String manifestUrl, publicKeySpki;
  final Set<String> _hosts;
  final Future<Uint8List> Function(Uri, int)? readMetadata;
  final DateTime Function() _clock;

  UpdateStatus _status = UpdateStatus.idle;
  String _installedVersion = 'Version unavailable';
  int _installedVersionCode = 0;
  String _packageId = '';
  String _channel = 'android';
  int _sdkInt = 0;
  String _signingCertSha256 = '';
  String? _availableVersion, _releaseNotes, _error;
  double? _progress;
  bool _postponed = false, _busy = false, _checking = false;
  bool _transferring = false, _applying = false, _disposed = false;
  bool _initialized = false, _identityReady = false, _foreground = true;
  DateTime? _lastAutoCheck;
  PrivateReleaseManifest? _pendingManifest;
  final _seenArtifacts = <int, PrivateReleaseManifest>{};
  int _playEventRevision = 0;
  String? _downloadedApkPath;
  StreamSubscription<dynamic>? _eventSub;
  Timer? _periodicCheck;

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
  bool get applying => _applying;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void setBusy(bool value) {
    if (_busy == value) return;
    _busy = value;
    _notify();
    if (!value && _foreground && _identityReady) {
      unawaited(checkForUpdates());
    }
  }

  @override
  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (defaultTargetPlatform != TargetPlatform.android) {
      _status = UpdateStatus.unsupported;
      _notify();
      return;
    }
    final binding = WidgetsBinding.instance;
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    _eventSub = _events.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (_) {},
    );
    // Automatic checks are foreground-only and never launch an installer.
    _periodicCheck = Timer.periodic(_throttle, (_) {
      if (_foreground && !_busy) unawaited(checkForUpdates());
    });
    unawaited(checkForUpdates());
  }

  Future<void> _readInstalledIdentity() async {
    final info = await _method.invokeMapMethod<String, dynamic>(
      'getInstalledInfo',
    );
    final package = info?['packageId'];
    final channel = info?['channel'];
    final code = info?['versionCode'];
    final version = info?['versionName'];
    final sdk = info?['sdkInt'];
    final cert = PrivateReleaseManifest.normalizeFingerprint(
      '${info?['signingCertSha256'] ?? ''}',
    );
    if (package is! String ||
        package.isEmpty ||
        version is! String ||
        version.isEmpty ||
        code is! int ||
        code < 1 ||
        sdk is! int ||
        sdk < 21 ||
        (channel != 'play' && channel != 'private') ||
        (channel == 'private' && !RegExp(r'^[0-9a-f]{64}$').hasMatch(cert))) {
      throw const FormatException(
        'Android update identity is unavailable. No update was authorized.',
      );
    }
    _packageId = package;
    _channel = channel as String;
    _installedVersionCode = code;
    _installedVersion = '$version+$code';
    _sdkInt = sdk;
    _signingCertSha256 = cert;
    _identityReady = true;
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && !_busy) {
      // A Play download may have completed while Flutter was backgrounded.
      unawaited(checkForUpdates());
    }
  }

  void _handleEvent(dynamic event) {
    if (_disposed || event is! Map || !_identityReady) return;
    final type = event['type'];
    if (type == 'progress' &&
        (_transferring ||
            (_channel == 'play' && _status == UpdateStatus.downloading))) {
      final done = event['downloaded'];
      final total = event['total'];
      _progress = done is num && total is num && total > 0
          ? (done / total).clamp(0.0, 1.0).toDouble()
          : null;
    } else if (_channel == 'play' && type == 'play_downloaded') {
      _playEventRevision++;
      _availableVersion ??= 'Google Play update';
      _releaseNotes =
          'Downloaded from Google Play. Install when work is saved.';
      _progress = 1;
      _status = UpdateStatus.readyToInstall;
      _error = null;
    } else if (_channel == 'play' &&
        (type == 'play_failed' || type == 'play_canceled')) {
      _playEventRevision++;
      _status = UpdateStatus.available;
      _availableVersion ??= 'Google Play update';
      _progress = null;
      _error = type == 'play_canceled'
          ? 'Google Play update canceled. You can try again.'
          : 'Google Play update failed. You can try again.';
    } else {
      return;
    }
    _notify();
  }

  @override
  Future<void> checkForUpdates({bool manual = false}) async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        _disposed ||
        _checking ||
        _transferring ||
        _applying ||
        _busy ||
        (manual && _status == UpdateStatus.downloading)) {
      return;
    }
    // Reconcile a Play download after returning from Play even if the normal
    // throttle has not elapsed. The private transfer has its own single flight.
    if (!manual &&
        _lastAutoCheck != null &&
        !(_channel == 'play' && _status == UpdateStatus.downloading) &&
        _clock().difference(_lastAutoCheck!) < _throttle) {
      return;
    }
    _checking = true;
    final previous = _status;
    final playRevision = _playEventRevision;
    if (manual) {
      _postponed = false;
      _status = UpdateStatus.checking;
      _error = null;
      _notify();
    }
    try {
      if (!_identityReady) await _readInstalledIdentity();
      if (_disposed) return;
      if (_channel == 'play') {
        await _checkPlay();
      } else {
        await _checkPrivate();
      }
      _lastAutoCheck = _clock();
      if (playRevision == _playEventRevision) _error = null;
    } on FormatException catch (error) {
      // A signed release with an invalid identity/artifact, or a failed
      // signature, is not a temporary network outage. Retire any old receipt.
      _clearRelease();
      _status = UpdateStatus.error;
      _error = error.message;
      _lastAutoCheck = _clock();
    } catch (error) {
      if (playRevision == _playEventRevision &&
          (manual || previous == UpdateStatus.checking || !_identityReady)) {
        final retained =
            previous == UpdateStatus.available ||
            previous == UpdateStatus.readyToInstall ||
            previous == UpdateStatus.downloading;
        _status = retained ? previous : UpdateStatus.error;
        _error = error is _CheckUnavailable
            ? error.message
            : 'Update check unavailable. Your current app is unchanged.';
      }
      // Retry on a later resume after a transient outage; never claim current.
    } finally {
      _checking = false;
      _notify();
    }
  }

  Future<void> _checkPlay() async {
    final before = _playEventRevision;
    final res = await _method.invokeMapMethod<String, dynamic>(
      'playCheckForUpdate',
    );
    if (before != _playEventRevision || _disposed) return;
    final state = res?['state'];
    if (state == 'downloaded') {
      _availableVersion ??= 'Google Play update';
      _releaseNotes =
          'Downloaded from Google Play. Install when work is saved.';
      _progress = 1;
      _status = UpdateStatus.readyToInstall;
    } else if (state == 'downloading') {
      _availableVersion ??= 'Google Play update';
      _status = UpdateStatus.downloading;
    } else if (state == 'available') {
      final code = res?['availableVersionCode'];
      final version = code is int ? 'Build $code' : 'Google Play update';
      if (_availableVersion != version) _postponed = false;
      _availableVersion = version;
      _releaseNotes = 'Available through Google Play.';
      _progress = null;
      _status = UpdateStatus.available;
    } else if (state == 'none') {
      _clearRelease();
      _status = UpdateStatus.upToDate;
    } else {
      throw const _CheckUnavailable('Google Play could not check for updates.');
    }
  }

  bool _approved(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      _hosts.contains(uri.host.toLowerCase());

  Future<Uint8List> _httpsGetBytes(Uri uri, int maxBytes) async {
    var current = uri;
    for (var hops = 0; hops <= 5; hops++) {
      if (!_approved(current)) {
        throw const FormatException(
          'Update URL must use an approved HTTPS host.',
        );
      }
      final caPem = _resolvePinnedCaPem();
      final ctx = SecurityContext(withTrustedRoots: caPem.isEmpty);
      if (caPem.isNotEmpty) ctx.setTrustedCertificatesBytes(utf8.encode(caPem));
      final client = HttpClient(context: ctx)
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final req = await client
            .getUrl(current)
            .timeout(const Duration(seconds: 12));
        req.followRedirects = false;
        req.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        if (_channelAuthTokenConfig.isNotEmpty &&
            current.origin == uri.origin) {
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $_channelAuthTokenConfig',
          );
        }
        final resp = await req.close().timeout(const Duration(seconds: 15));
        if ([301, 302, 303, 307, 308].contains(resp.statusCode)) {
          final location = resp.headers.value(HttpHeaders.locationHeader);
          if (location == null || location.isEmpty) {
            throw const _CheckUnavailable('Update redirect was incomplete.');
          }
          current = current.resolve(location);
          continue;
        }
        if (resp.statusCode != 200) {
          throw const _CheckUnavailable(
            'Update service is temporarily unavailable.',
          );
        }
        final bytes = <int>[];
        await for (final chunk in resp.timeout(const Duration(seconds: 15))) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const FormatException('Update metadata exceeded safe size.');
          }
          bytes.addAll(chunk);
        }
        return Uint8List.fromList(bytes);
      } finally {
        client.close(force: true);
      }
    }
    throw const FormatException('Update channel exceeded redirect limit.');
  }

  Future<void> _checkPrivate() async {
    if (manifestUrl.isEmpty || publicKeySpki.isEmpty) {
      throw const FormatException(
        'Private update channel is not configured for this build.',
      );
    }
    final uri = Uri.parse(manifestUrl);
    if (!_approved(uri)) {
      throw const FormatException(
        'Update URL must use an approved HTTPS host.',
      );
    }
    final connected =
        await _method.invokeMethod<bool>('isNetworkConnected') ?? false;
    if (!connected) {
      throw const _CheckUnavailable('Offline. Reconnect to check for updates.');
    }
    final read = readMetadata ?? _httpsGetBytes;
    final raw = await read(uri, 64 * 1024);
    final rawSig = await read(uri.replace(path: '${uri.path}.sig'), 4096);
    if (raw.isEmpty ||
        raw.length > 64 * 1024 ||
        rawSig.isEmpty ||
        rawSig.length > 4096) {
      throw const FormatException('Update metadata exceeded safe size.');
    }
    // Verify exactly the delivered bytes, before decoding or parsing JSON.
    final verified = await _method.invokeMethod<bool>('verifySignature', {
      'payload': raw,
      'signatureBase64': utf8.decode(rawSig).trim(),
      'publicKeySpkiBase64': publicKeySpki,
    });
    if (verified != true) {
      throw const FormatException(
        'Update manifest signature check failed. Update rejected.',
      );
    }
    final manifest = PrivateReleaseManifest.parseAndValidate(
      rawJson: utf8.decode(raw),
      expectedPackageId: _packageId,
      expectedChannel: _channel,
      installedVersionCode: _installedVersionCode,
      deviceAndroidSdk: _sdkInt,
      expectedSigningCertSha256: _signingCertSha256,
      allowedHosts: _hosts,
      allowInstalledVersion: true,
    );
    if (manifest.versionCode == _installedVersionCode) {
      _clearRelease();
      _status = UpdateStatus.upToDate;
      return;
    }
    final old = _pendingManifest;
    final same = old != null && old.sameArtifactAs(manifest);
    final seen = _seenArtifacts[manifest.versionCode];
    if (seen != null && !seen.sameArtifactAs(manifest)) {
      throw const FormatException(
        'Update artifact changed without a new build number. Update rejected.',
      );
    }
    _seenArtifacts[manifest.versionCode] = manifest;
    if (!same) {
      _downloadedApkPath = null;
      _progress = null;
      _postponed = false;
    }
    _pendingManifest = manifest;
    _availableVersion = '${manifest.versionName}+${manifest.versionCode}';
    _releaseNotes = manifest.releaseNotes.isEmpty
        ? null
        : manifest.releaseNotes;
    _status = _downloadedApkPath == null
        ? UpdateStatus.available
        : UpdateStatus.readyToInstall;
  }

  void _clearRelease() {
    _pendingManifest = null;
    _downloadedApkPath = null;
    _availableVersion = null;
    _releaseNotes = null;
    _progress = null;
    _postponed = false;
  }

  Map<String, Object> _artifactArgs(PrivateReleaseManifest manifest) => {
    'expectedBytes': manifest.byteLength,
    'expectedSha256': manifest.sha256,
    'expectedPackageId': _packageId,
    'expectedVersionCode': manifest.versionCode,
    'expectedSigningCertSha256': manifest.signingCertSha256,
  };

  @override
  Future<void> downloadUpdate() async {
    if (_disposed ||
        !_identityReady ||
        _checking ||
        _transferring ||
        _applying ||
        _status != UpdateStatus.available) {
      return;
    }
    final manifest = _pendingManifest;
    if (_channel != 'play' && manifest == null) return;
    _error = null;
    _postponed = false;
    _transferring = true;
    _status = UpdateStatus.downloading;
    _progress = null;
    _notify();
    try {
      if (_channel == 'play') {
        final started =
            await _method.invokeMethod<bool>('playStartFlexibleUpdate') ??
            false;
        if (!started && _status == UpdateStatus.downloading) {
          _status = UpdateStatus.available;
          _error = 'Google Play update could not start. Try again.';
        }
        return;
      }
      _downloadedApkPath = null;
      final path = await _method.invokeMethod<String>('downloadAndVerifyApk', {
        ..._artifactArgs(manifest!),
        'url': manifest.apkUrl.toString(),
        'authToken': _channelAuthTokenConfig,
        'authOrigin': Uri.parse(manifestUrl).origin,
        'pinnedCaPem': _resolvePinnedCaPem(),
        'allowedHosts': _hosts.toList(),
      });
      if (path == null || path.isEmpty) {
        throw const FormatException('Download did not produce a verified APK.');
      }
      _downloadedApkPath = path;
      _progress = 1;
      _status = UpdateStatus.readyToInstall;
    } catch (error) {
      _downloadedApkPath = null;
      _progress = null;
      _status = UpdateStatus.available;
      _error = error is PlatformException
          ? error.message ?? 'Download failed. Try again.'
          : error is FormatException
          ? error.message
          : 'Download failed. Your current app is unchanged.';
    } finally {
      _transferring = false;
      _notify();
    }
  }

  @override
  Future<void> applyUpdate() async {
    if (_disposed ||
        _checking ||
        _transferring ||
        _applying ||
        _status != UpdateStatus.readyToInstall) {
      return;
    }
    if (_busy) {
      _error = 'Save or close your active edit before installing the update.';
      _notify();
      return;
    }
    _applying = true;
    _error = null;
    _notify();
    try {
      if (_channel == 'play') {
        await _method.invokeMethod<void>('playCompleteUpdate');
        return;
      }
      final path = _downloadedApkPath;
      final manifest = _pendingManifest;
      if (path == null || manifest == null) return;
      final canInstall =
          await _method.invokeMethod<bool>('canRequestPackageInstalls') ??
          false;
      if (_busy || _disposed) return;
      if (!canInstall) {
        await _method.invokeMethod<void>('openUnknownAppSourcesSettings');
        _error = 'Allow installs from Inspector Assistant in Android settings, then tap Install update again.';
        return;
      }
      await _method.invokeMethod<void>('launchInstaller', {
        ..._artifactArgs(manifest),
        'filePath': path,
      });
    } catch (error) {
      if (error is PlatformException &&
          error.code == 'UPDATE_REVALIDATE_FAILED') {
        _downloadedApkPath = null;
        _progress = null;
        _status = UpdateStatus.available;
      }
      _error = error is PlatformException
          ? error.message ?? 'Installer could not be opened.'
          : 'Installer could not be opened. Your current app is unchanged.';
    } finally {
      _applying = false;
      _notify();
    }
  }

  @override
  void postponeUpdate() {
    _postponed = true;
    _notify();
  }

  @override
  void clearError() {
    _error = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _periodicCheck?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _eventSub?.cancel();
    super.dispose();
  }
}

class _CheckUnavailable implements Exception {
  const _CheckUnavailable(this.message);
  final String message;
}
