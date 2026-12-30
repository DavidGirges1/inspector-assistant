import 'dart:convert';

/// Validated release manifest for the private Android update channel.
class PrivateReleaseManifest {
  const PrivateReleaseManifest({
    required this.packageId,
    required this.channel,
    required this.minAndroidSdk,
    required this.versionCode,
    required this.versionName,
    required this.apkUrl,
    required this.byteLength,
    required this.sha256,
    required this.signingCertSha256,
    required this.releaseNotes,
  });

  final String packageId;
  final String channel;
  final int minAndroidSdk;
  final int versionCode;
  final String versionName;
  final Uri apkUrl;
  final int byteLength;
  final String sha256;
  final String signingCertSha256;
  final String releaseNotes;

  /// A version must bind its exact immutable APK, not merely its version code.
  bool sameArtifactAs(PrivateReleaseManifest other) =>
      packageId == other.packageId &&
      channel == other.channel &&
      versionCode == other.versionCode &&
      versionName == other.versionName &&
      minAndroidSdk == other.minAndroidSdk &&
      byteLength == other.byteLength &&
      sha256 == other.sha256 &&
      signingCertSha256 == other.signingCertSha256;

  /// Normalizes a SHA-256 hex fingerprint (strips colons/whitespace, lowercase).
  static String normalizeFingerprint(String raw) =>
      raw.replaceAll(RegExp(r'[\s:]'), '').toLowerCase();

  /// Parses and validates a signed manifest against the installed app identity.
  /// Throws [FormatException] for any mismatch, downgrade, untrusted host,
  /// non-HTTPS URL, unsupported OS, or malformed field.
  static PrivateReleaseManifest parseAndValidate({
    required String rawJson,
    required String expectedPackageId,
    required String expectedChannel,
    required int installedVersionCode,
    required int deviceAndroidSdk,
    required String expectedSigningCertSha256,
    required Set<String> allowedHosts,
    bool allowInstalledVersion = false,
  }) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      throw const FormatException('Update manifest is not valid JSON.');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Update manifest must be a JSON object.');
    }

    String reqString(String key) {
      final v = decoded[key];
      if (v is! String || v.trim().isEmpty) {
        throw FormatException('Update manifest missing "$key".');
      }
      return v.trim();
    }

    int reqInt(String key) {
      final v = decoded[key];
      if (v is! int) {
        throw FormatException(
          'Update manifest field "$key" must be an integer.',
        );
      }
      return v;
    }

    final packageId = reqString('packageId');
    if (packageId != expectedPackageId) {
      throw FormatException('Update package mismatch: $packageId.');
    }
    final channel = reqString('channel');
    if (channel != expectedChannel) {
      throw FormatException('Update channel mismatch: $channel.');
    }
    final minAndroidSdk = reqInt('minAndroidSdk');
    if (minAndroidSdk < 21 || deviceAndroidSdk < minAndroidSdk) {
      throw FormatException(
        'This update requires Android API $minAndroidSdk or newer.',
      );
    }
    final versionCode = reqInt('versionCode');
    if (versionCode < installedVersionCode ||
        (versionCode == installedVersionCode && !allowInstalledVersion) ||
        versionCode < 1 ||
        versionCode > 2100000000) {
      throw FormatException(
        'Update version $versionCode is not newer than installed $installedVersionCode.',
      );
    }
    final versionName = reqString('versionName');
    final apkUrl = Uri.tryParse(reqString('apkUrl'));
    if (apkUrl == null ||
        apkUrl.scheme != 'https' ||
        apkUrl.host.isEmpty ||
        apkUrl.userInfo.isNotEmpty ||
        apkUrl.hasFragment ||
        !allowedHosts.contains(apkUrl.host.toLowerCase())) {
      throw const FormatException(
        'Update download URL must use HTTPS on an approved host.',
      );
    }
    final byteLength = reqInt('byteLength');
    if (byteLength <= 0 || byteLength > 512 * 1024 * 1024) {
      throw const FormatException('Update APK size is outside safe bounds.');
    }
    final sha256 = reqString('sha256').toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw const FormatException('Update SHA-256 hash is malformed.');
    }
    final signingCertSha256 = normalizeFingerprint(
      reqString('signingCertSha256'),
    );
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(signingCertSha256)) {
      throw const FormatException('Update signing fingerprint is malformed.');
    }
    final expectedNorm = normalizeFingerprint(expectedSigningCertSha256);
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedNorm) ||
        signingCertSha256 != expectedNorm) {
      throw const FormatException(
        'Update signing certificate does not match the installed app.',
      );
    }
    final notesRaw = decoded['releaseNotes'];
    final releaseNotes = notesRaw is String ? notesRaw.trim() : '';

    return PrivateReleaseManifest(
      packageId: packageId,
      channel: channel,
      minAndroidSdk: minAndroidSdk,
      versionCode: versionCode,
      versionName: versionName,
      apkUrl: apkUrl,
      byteLength: byteLength,
      sha256: sha256,
      signingCertSha256: signingCertSha256,
      releaseNotes: releaseNotes,
    );
  }
}
