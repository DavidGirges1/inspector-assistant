import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/updates/android_updater.dart';
import 'package:inspector_assistant/updates/updater.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState;

const _pkg = 'com.inspectorassistant.inspector_assistant';
const _cert =
    '794e8330558e85b92a21b97dfbe17de577d797106abd3f227a2ed806a719caaf';
const _sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _otherHash =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _main = MethodChannel('inspector_assistant/updater');
const _events = MethodChannel('inspector_assistant/updater_events');

class _Harness {
  _Harness({this.channel = 'private'});
  final String channel;
  final history = <MethodCall>[];
  var manifest = <String, Object>{
    'packageId': _pkg,
    'channel': 'private',
    'minAndroidSdk': 24,
    'versionCode': 5,
    'versionName': '1.0.3',
    'apkUrl': 'https://updates.example.invalid/immutable/app.apk',
    'byteLength': 100,
    'sha256': _sha,
    'signingCertSha256': _cert,
    'releaseNotes': 'Synthetic release',
  };
  bool connected = true, signatureValid = true, canInstall = true;
  bool playCheckUnavailable = false,
      rejectInstaller = false,
      failPlayComplete = false;
  DateTime clock = DateTime.utc(2026, 1, 1);
  String playState = 'available';
  String installedCert = _cert;
  Completer<String>? downloadGate;
  Completer<bool>? permissionGate;
  Completer<Map<String, Object>>? playCheckGate;
  Uint8List? verifiedBytes;
  late AndroidUpdater updater;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Uint8List get raw =>
      Uint8List.fromList(utf8.encode(' ${jsonEncode(manifest)}\n'));
  int count(String method) =>
      history.where((call) => call.method == method).length;
  MethodCall last(String method) =>
      history.lastWhere((call) => call.method == method);

  Future<void> start() async {
    messenger.setMockMethodCallHandler(_events, (_) async => null);
    messenger.setMockMethodCallHandler(_main, (call) async {
      history.add(call);
      switch (call.method) {
        case 'getInstalledInfo':
          return {
            'packageId': _pkg,
            'channel': channel,
            'versionCode': 4,
            'versionName': '1.0.2',
            'sdkInt': 34,
            'signingCertSha256': installedCert,
          };
        case 'isNetworkConnected':
          return connected;
        case 'verifySignature':
          verifiedBytes = call.arguments['payload'] as Uint8List;
          return signatureValid;
        case 'downloadAndVerifyApk':
          return downloadGate == null
              ? '/private/cache/updates/pending-update.apk'
              : await downloadGate!.future;
        case 'canRequestPackageInstalls':
          return permissionGate == null
              ? canInstall
              : await permissionGate!.future;
        case 'openUnknownAppSourcesSettings':
          return null;
        case 'launchInstaller':
          if (rejectInstaller) {
            throw PlatformException(
              code: 'UPDATE_REVALIDATE_FAILED',
              message: 'Checksum changed. Download again.',
            );
          }
          return null;
        case 'playCheckForUpdate':
          if (playCheckUnavailable) {
            throw PlatformException(code: 'PLAY_CHECK_UNAVAILABLE');
          }
          return playCheckGate == null
              ? {'state': playState, 'availableVersionCode': 7}
              : await playCheckGate!.future;
        case 'playStartFlexibleUpdate':
          return true;
        case 'playCompleteUpdate':
          if (failPlayComplete) {
            throw PlatformException(
              code: 'PLAY_INSTALL_FAILED',
              message: 'Play refused completion.',
            );
          }
          return null;
        default:
          throw MissingPluginException(call.method);
      }
    });
    updater = AndroidUpdater(
      manifestUrl: 'https://updates.example.invalid/manifest.json',
      publicKeySpki: 'synthetic-test-key',
      allowedHosts: 'updates.example.invalid',
      clock: () => clock,
      readMetadata: (uri, _) async => uri.path.endsWith('.sig')
          ? Uint8List.fromList(utf8.encode('synthetic-signature'))
          : raw,
    );
    addTearDown(() {
      updater.dispose();
      messenger.setMockMethodCallHandler(_main, null);
      messenger.setMockMethodCallHandler(_events, null);
    });
    await updater.initialize();
    await settle();
  }

  Future<void> event(Map<String, Object> event) async {
    await messenger.handlePlatformMessage(
      _events.name,
      const StandardMethodCodec().encodeSuccessEnvelope(event),
      (_) {},
    );
    await settle();
  }
}

Future<void> settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('auto check verifies exact metadata, serial transfer, same-release recheck and guarded installer retry', () async {
    final h = _Harness();
    await h.start();
    final u = h.updater;
    expect(u.installedVersion, '1.0.2+4');
    expect(u.status, UpdateStatus.available);
    expect(u.availableVersion, '1.0.3+5');
    expect(h.verifiedBytes, h.raw); // including leading/trailing bytes
    expect(h.count('downloadAndVerifyApk'), 0);
    expect(h.count('launchInstaller'), 0);
    h.downloadGate = Completer<String>();
    final transfer = u.downloadUpdate();
    await settle();
    expect(u.status, UpdateStatus.downloading);
    await h.event({'type': 'progress', 'downloaded': 37, 'total': 100});
    expect(u.progress, .37);
    await u.checkForUpdates(manual: true);
    await u.downloadUpdate();
    await u.applyUpdate();
    expect(h.count('verifySignature'), 1);
    expect(h.count('downloadAndVerifyApk'), 1);
    expect(h.count('launchInstaller'), 0);
    h.downloadGate!.complete('/private/cache/updates/pending-update.apk');
    await transfer;
    expect(u.status, UpdateStatus.readyToInstall);
    await h.event({'type': 'progress', 'downloaded': 20, 'total': 100});
    expect(u.status, UpdateStatus.readyToInstall);
    expect(u.progress, 1);
    u.postponeUpdate();
    expect(u.postponed, isTrue);
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.readyToInstall);
    expect(u.postponed, isFalse);
    h.connected = false;
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.readyToInstall);
    expect(u.error, contains('Offline'));
    h.connected = true;
    var changes = 0;
    u.addListener(() => changes++);
    u.setBusy(true);
    u.setBusy(true);
    expect(changes, 1);
    await u.applyUpdate();
    expect(u.error, contains('Save or close'));
    expect(h.count('launchInstaller'), 0);
    u.setBusy(false);
    h.canInstall = false;
    await u.applyUpdate();
    expect(h.count('openUnknownAppSourcesSettings'), 1);
    expect(u.status, UpdateStatus.readyToInstall);
    expect(h.count('launchInstaller'), 0);
    h.permissionGate = Completer<bool>();
    final installing = u.applyUpdate();
    await settle();
    expect(u.applying, isTrue);
    await u.applyUpdate();
    await u.checkForUpdates(manual: true);
    expect(h.count('canRequestPackageInstalls'), 2);
    h.permissionGate!.complete(true);
    await installing;
    expect(u.applying, isFalse);
    expect(h.count('launchInstaller'), 1);
    expect(h.last('launchInstaller').arguments['expectedVersionCode'], 5);
    expect(h.last('launchInstaller').arguments['expectedSha256'], _sha);
    h.permissionGate = null;
    h.canInstall = true;
    h.rejectInstaller = true;
    await u.applyUpdate();
    expect(u.status, UpdateStatus.available);
    expect(u.error, contains('Checksum changed'));
    expect(u.progress, isNull);
  });

  test('superseding and withdrawn release metadata invalidates old installer receipt', () async {
    final h = _Harness();
    await h.start();
    final u = h.updater;
    await u.downloadUpdate();
    expect(u.status, UpdateStatus.readyToInstall);
    h.manifest['versionCode'] = 6;
    h.manifest['sha256'] = _otherHash;
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.available);
    expect(u.availableVersion, endsWith('+6'));
    await u.applyUpdate();
    expect(h.count('launchInstaller'), 0);
    await u.downloadUpdate();
    expect(
      h.last('downloadAndVerifyApk').arguments['expectedSha256'],
      _otherHash,
    );
    expect(h.last('downloadAndVerifyApk').arguments['expectedVersionCode'], 6);
    h.manifest['sha256'] = _sha; // same version code with new bytes
    for (var i = 0; i < 2; i++) {
      await u.checkForUpdates(manual: true);
      expect(u.status, UpdateStatus.error);
      expect(u.error, contains('without a new build number'));
    }
    h.manifest['versionCode'] = 4;
    h.manifest['versionName'] = '1.0.2';
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.upToDate);
    expect(u.availableVersion, isNull);
    await u.applyUpdate();
    expect(h.count('launchInstaller'), 0);
    h.manifest['signingCertSha256'] = _otherHash;
    await u.checkForUpdates(manual: true);
    expect(
      u.status,
      UpdateStatus.error,
    ); // equal-code manifests still fully validated
    expect(u.error, contains('signing certificate'));
  });

  test('offline bootstrap retries on resume, throttles, and never starts downloads or installs', () async {
    final h = _Harness()..connected = false;
    await h.start();
    final u = h.updater;
    expect(u.status, isNot(UpdateStatus.upToDate));
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.error);
    h.connected = true;
    u.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settle();
    expect(u.status, UpdateStatus.available);
    expect(h.count('verifySignature'), 1);
    u.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settle();
    expect(h.count('verifySignature'), 1);
    h.clock = h.clock.add(const Duration(minutes: 16));
    u.setBusy(true);
    u.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settle();
    expect(h.count('verifySignature'), 1);
    u.setBusy(false);
    await settle();
    expect(h.count('verifySignature'), 2);
    expect(h.count('downloadAndVerifyApk'), 0);
    expect(h.count('launchInstaller'), 0);
  });

  test('invalid signature, unknown installed signer and incompatible SDK fail closed', () async {
    final h = _Harness()..signatureValid = false;
    await h.start();
    expect(h.updater.status, UpdateStatus.error);
    expect(h.updater.error, contains('signature'));
    h.signatureValid = true;
    h.manifest['minAndroidSdk'] = 35;
    await h.updater.checkForUpdates(manual: true);
    expect(h.updater.status, UpdateStatus.error);
    expect(h.updater.error, contains('requires Android API'));
    await h.updater.downloadUpdate();
    expect(h.count('downloadAndVerifyApk'), 0);
  });

  test(
    'missing installed signer cannot authorize the private channel',
    () async {
      final h = _Harness()..installedCert = '';
      await h.start();
      expect(h.updater.status, UpdateStatus.error);
      expect(h.updater.error, contains('identity'));
      expect(h.count('verifySignature'), 0);
    },
  );

  test('Play failures are not up-to-date; cancel, resume and completion are recoverable', () async {
    final h = _Harness(channel: 'play')..playCheckUnavailable = true;
    await h.start();
    final u = h.updater;
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.error);
    h.playCheckUnavailable = false;
    await u.checkForUpdates(manual: true);
    expect(u.status, UpdateStatus.available);
    await u.downloadUpdate();
    expect(u.status, UpdateStatus.downloading);
    await h.event({'type': 'play_canceled'});
    expect(u.status, UpdateStatus.available);
    expect(u.error, contains('canceled'));
    await u.downloadUpdate();
    expect(u.status, UpdateStatus.downloading);
    h.playState = 'downloaded';
    u.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settle();
    expect(u.status, UpdateStatus.readyToInstall);
    expect(h.count('downloadAndVerifyApk'), 0);
    h.failPlayComplete = true;
    await u.applyUpdate();
    expect(u.error, contains('refused completion'));
    expect(u.status, UpdateStatus.readyToInstall);
    h.failPlayComplete = false;
    await u.applyUpdate();
    expect(h.count('playCompleteUpdate'), 2);
    expect(h.count('launchInstaller'), 0);
  });

  test('late Play check cannot overwrite a newer downloaded event', () async {
    final h = _Harness(channel: 'play');
    await h.start();
    h.playCheckGate = Completer<Map<String, Object>>();
    final checking = h.updater.checkForUpdates(manual: true);
    await settle();
    expect(h.updater.status, UpdateStatus.checking);
    await h.event({'type': 'play_downloaded'});
    h.playCheckGate!.complete({
      'state': 'available',
      'availableVersionCode': 7,
    });
    await checking;
    expect(h.updater.status, UpdateStatus.readyToInstall);
  });
}
