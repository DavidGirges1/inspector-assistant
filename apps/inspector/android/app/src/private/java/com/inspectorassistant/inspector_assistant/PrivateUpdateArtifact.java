package com.inspectorassistant.inspector_assistant;

import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.math.BigInteger;
import java.security.KeyFactory;
import java.security.MessageDigest;
import java.security.Signature;
import java.security.interfaces.ECPublicKey;
import java.security.spec.X509EncodedKeySpec;
import java.security.spec.ECFieldFp;
import java.util.Locale;

/** Immutable signed-artifact identity and cryptographic checks for the private channel. */
final class PrivateUpdateArtifact {
    final long bytes;
    final String sha256;
    final String packageId;
    final long versionCode;
    final String certificate;

    PrivateUpdateArtifact(long bytes, String sha256, String packageId, long versionCode, String certificate) {
        if (bytes < 1 || bytes > 512L * 1024 * 1024 ||
                !isFingerprint(sha256) || !isFingerprint(certificate) ||
                packageId.isEmpty() || versionCode < 1 || versionCode > 2100000000L) {
            throw new SecurityException("Invalid signed update artifact metadata.");
        }
        this.bytes = bytes;
        this.sha256 = sha256;
        this.packageId = packageId;
        this.versionCode = versionCode;
        this.certificate = certificate;
    }

    private static boolean isFingerprint(String value) {
        return value != null && value.matches("[0-9a-f]{64}");
    }

    boolean sameArtifact(PrivateUpdateArtifact other) {
        return bytes == other.bytes && versionCode == other.versionCode &&
                packageId.equals(other.packageId) && sha256.equals(other.sha256) &&
                certificate.equals(other.certificate);
    }

    void verifyInstalled(String installedPackage, long installedVersion, String installedCertificate) {
        if (!packageId.equals(installedPackage) || versionCode <= installedVersion ||
                !certificate.equals(installedCertificate)) {
            throw new SecurityException("Update identity does not match the installed app or is not newer.");
        }
    }

    void verifyArchiveIdentity(String archivePackage, long archiveVersion, String[] signers) {
        if (!packageId.equals(archivePackage) || archiveVersion != versionCode ||
                signers.length != 1 || !certificate.equals(signers[0])) {
            throw new SecurityException("APK package, build number or current signing certificate does not match the update.");
        }
    }

    void verifyFile(File file) throws IOException {
        if (!file.isFile() || file.length() != bytes) {
            throw new SecurityException("Verified APK is missing or incomplete. Download it again.");
        }
        MessageDigest digest = newDigest();
        long readBytes = 0;
        byte[] buffer = new byte[64 * 1024];
        try (FileInputStream input = new FileInputStream(file)) {
            for (int read; (read = input.read(buffer)) != -1;) {
                readBytes += read;
                if (readBytes > bytes) throw new SecurityException("Update exceeded its signed size.");
                digest.update(buffer, 0, read);
            }
        }
        if (readBytes != bytes || !sha256.equals(hex(digest.digest()))) {
            throw new SecurityException("Update APK checksum no longer matches. Download it again.");
        }
    }

    static MessageDigest newDigest() {
        try { return MessageDigest.getInstance("SHA-256"); }
        catch (Exception e) { throw new IllegalStateException("SHA-256 is unavailable.", e); }
    }

    static String hex(byte[] data) {
        StringBuilder result = new StringBuilder(data.length * 2);
        for (byte value : data) result.append(String.format(Locale.ROOT, "%02x", value & 255));
        return result.toString();
    }

    static boolean verifyManifest(byte[] raw, byte[] signature, byte[] publicSpki) {
        if (raw == null || raw.length < 1 || raw.length > 65536 ||
                signature == null || signature.length > 4096 || publicSpki == null || publicSpki.length > 1024) return false;
        try {
            ECPublicKey key = (ECPublicKey) KeyFactory.getInstance("EC").generatePublic(new X509EncodedKeySpec(publicSpki));
            // The enrolled P-256 key is pinned by the app. Never accept a key
            // delivered by the update server, or a non-256-bit EC curve.
            if (!(key.getParams().getCurve().getField() instanceof ECFieldFp) ||
                    !((ECFieldFp) key.getParams().getCurve().getField()).getP().equals(new BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF", 16)) ||
                    !key.getParams().getOrder().equals(new BigInteger("FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551", 16))) return false;
            Signature verifier = Signature.getInstance("SHA256withECDSA");
            verifier.initVerify(key);
            verifier.update(raw);
            return verifier.verify(signature);
        } catch (Exception e) { return false; }
    }
}
