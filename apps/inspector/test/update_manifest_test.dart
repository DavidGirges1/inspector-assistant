import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inspector_assistant/updates/private_manifest.dart';

void main() {
  const cert =
      '794e8330558e85b92a21b97dfbe17de577d797106abd3f227a2ed806a719caaf';
  const sha =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  Map<String, Object> validManifest() => {
    'packageId': 'com.inspectorassistant.inspector_assistant',
    'channel': 'private',
    'minAndroidSdk': 24,
    'versionCode': 3,
    'versionName': '1.0.1',
    'apkUrl': 'https://127.0.0.1:18568/inspector-assistant-private-1.0.1+3.apk',
    'byteLength': 25000000,
    'sha256': sha,
    'signingCertSha256': cert,
    'releaseNotes': 'Offline stability update',
  };

  PrivateReleaseManifest validate(
    Map<String, Object> data, {
    int installedVersionCode = 2,
    int sdk = 34,
  }) => PrivateReleaseManifest.parseAndValidate(
    rawJson: jsonEncode(data),
    expectedPackageId: 'com.inspectorassistant.inspector_assistant',
    expectedChannel: 'private',
    installedVersionCode: installedVersionCode,
    deviceAndroidSdk: sdk,
    expectedSigningCertSha256: cert,
    allowedHosts: {'127.0.0.1'},
  );

  test('accepts a valid manifest from an approved HTTPS host', () {
    final m = validate(validManifest());
    expect(m.versionCode, 3);
    expect(m.versionName, '1.0.1');
    expect(m.channel, 'private');
    expect(m.sha256, sha);
    expect(m.signingCertSha256, cert);
  });

  test('rejects wrong package ID', () {
    final bad = validManifest()..['packageId'] = 'com.evil.clone';
    expect(() => validate(bad), throwsFormatException);
  });

  test('rejects wrong channel', () {
    final bad = validManifest()..['channel'] = 'play';
    expect(() => validate(bad), throwsFormatException);
  });

  test('rejects downgrade and equal version codes', () {
    expect(
      () => validate(validManifest(), installedVersionCode: 3),
      throwsFormatException,
    );
    expect(
      () => validate(validManifest(), installedVersionCode: 5),
      throwsFormatException,
    );
  });

  test('rejects non-HTTPS URLs and untrusted hosts', () {
    final http = validManifest()..['apkUrl'] = 'http://127.0.0.1:18568/app.apk';
    expect(() => validate(http), throwsFormatException);

    final evil = validManifest()..['apkUrl'] = 'https://evil.example/app.apk';
    expect(() => validate(evil), throwsFormatException);
  });

  test('rejects incompatible Android SDK version', () {
    final bad = validManifest()..['minAndroidSdk'] = 35;
    expect(() => validate(bad, sdk: 34), throwsFormatException);
  });

  test('rejects wrong signing certificate fingerprint', () {
    final bad = validManifest()
      ..['signingCertSha256'] =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    expect(() => validate(bad), throwsFormatException);
  });

  test('rejects malformed SHA-256 or invalid size', () {
    final badSha = validManifest()..['sha256'] = 'not-a-hash';
    expect(() => validate(badSha), throwsFormatException);

    final badSize = validManifest()..['byteLength'] = 0;
    expect(() => validate(badSize), throwsFormatException);
  });

  test('accepts GitHub Releases HTTPS URL when allowlisted', () {
    final gh = validManifest()
      ..['versionCode'] = 4
      ..['versionName'] = '1.0.2'
      ..['apkUrl'] =
          'https://github.com/DavidGirges1/inspector-assistant/releases/download/v1.0.2/inspector-assistant-private-1.0.2+4.apk';
    final parsed = PrivateReleaseManifest.parseAndValidate(
      rawJson: jsonEncode(gh),
      expectedPackageId: 'com.inspectorassistant.inspector_assistant',
      expectedChannel: 'private',
      installedVersionCode: 3,
      deviceAndroidSdk: 34,
      expectedSigningCertSha256: cert,
      allowedHosts: {'github.com', 'objects.githubusercontent.com'},
    );
    expect(parsed.apkUrl.host, 'github.com');
    expect(parsed.versionCode, 4);

    // Rejected when host is not allowlisted.
    expect(() => validate(gh), throwsFormatException);
  });
}
