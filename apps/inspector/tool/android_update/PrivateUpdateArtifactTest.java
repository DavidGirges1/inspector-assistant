package com.inspectorassistant.inspector_assistant;

import java.io.File;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.Signature;
import java.security.spec.ECGenParameterSpec;
import java.util.Base64;

/** JVM-only regression of the exact private-flavor artifact verifier. No Android SDK required. */
public final class PrivateUpdateArtifactTest {
    private static final String CERT = "794e8330558e85b92a21b97dfbe17de577d797106abd3f227a2ed806a719caaf";
    private static final String PACKAGE = "com.inspectorassistant.inspector_assistant";
    private static final String PUBLIC_SPKI = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEzn2a29zpl0La402pOJTugxpGXS5Nh5DgDEq7CKIA13rjEJaej8XKkLQ0RbNbcn3yVNvitgRwr2Ogxf/UNvSO9g==";
    interface Checked { void run() throws Exception; }
    private static void require(boolean value, String message) { if (!value) throw new AssertionError(message); }
    private static void reject(Checked action) throws Exception {
        try { action.run(); } catch (SecurityException expected) { return; }
        throw new AssertionError("Invalid update artifact was accepted");
    }
    private static KeyPair key(String curve) throws Exception {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec(curve));
        return generator.generateKeyPair(); // ephemeral synthetic test key only
    }
    private static byte[] sign(KeyPair key, byte[] bytes) throws Exception {
        Signature signer = Signature.getInstance("SHA256withECDSA");
        signer.initSign(key.getPrivate()); signer.update(bytes); return signer.sign();
    }
    public static void main(String[] args) throws Exception {
        byte[] data = new byte[] {1, 2, 3, 4};
        byte[] tampered = new byte[] {1, 2, 3, 5};
        String sha = PrivateUpdateArtifact.hex(PrivateUpdateArtifact.newDigest().digest(data));
        PrivateUpdateArtifact artifact = new PrivateUpdateArtifact(4, sha, PACKAGE, 5, CERT);
        artifact.verifyInstalled(PACKAGE, 4, CERT);
        artifact.verifyArchiveIdentity(PACKAGE, 5, new String[]{CERT});
        reject(() -> artifact.verifyInstalled(PACKAGE, 5, CERT));
        reject(() -> artifact.verifyInstalled(PACKAGE, 6, CERT));
        reject(() -> artifact.verifyInstalled("other.package", 4, CERT));
        reject(() -> artifact.verifyInstalled(PACKAGE, 4, ""));
        reject(() -> artifact.verifyArchiveIdentity(PACKAGE, 6, new String[]{CERT}));
        reject(() -> artifact.verifyArchiveIdentity("other.package", 5, new String[]{CERT}));
        reject(() -> artifact.verifyArchiveIdentity(PACKAGE, 5, new String[0]));
        reject(() -> artifact.verifyArchiveIdentity(PACKAGE, 5, new String[]{CERT, CERT}));
        reject(() -> new PrivateUpdateArtifact(0, sha, PACKAGE, 5, CERT));
        reject(() -> new PrivateUpdateArtifact(4, sha, PACKAGE, 5, ""));
        File file = File.createTempFile("synthetic-update-", ".apk");
        try {
            Files.write(file.toPath(), data);
            artifact.verifyFile(file);
            Files.write(file.toPath(), tampered);
            reject(() -> artifact.verifyFile(file));
            Files.write(file.toPath(), new byte[] {1, 2, 3});
            reject(() -> artifact.verifyFile(file));
        } finally { Files.deleteIfExists(file.toPath()); }
        require(artifact.sameArtifact(new PrivateUpdateArtifact(4, sha, PACKAGE, 5, CERT)), "same receipt");
        require(!artifact.sameArtifact(new PrivateUpdateArtifact(4, sha, PACKAGE, 6, CERT)), "stale receipt rejected");
        KeyPair p256 = key("secp256r1"), wrongKey = key("secp256r1"), wrongCurve = key("secp384r1");
        byte[] signature = sign(p256, data);
        require(PrivateUpdateArtifact.verifyManifest(data, signature, p256.getPublic().getEncoded()), "valid signature");
        require(!PrivateUpdateArtifact.verifyManifest(tampered, signature, p256.getPublic().getEncoded()), "tampered signed bytes");
        require(!PrivateUpdateArtifact.verifyManifest(data, signature, wrongKey.getPublic().getEncoded()), "untrusted signer");
        require(!PrivateUpdateArtifact.verifyManifest(data, sign(wrongCurve, data), wrongCurve.getPublic().getEncoded()), "wrong curve");
        require(!PrivateUpdateArtifact.verifyManifest(data, new byte[]{1,2}, p256.getPublic().getEncoded()), "malformed signature");
        System.out.println("PASS: immutable receipt, exact length/hash, package/version/single signer, P-256 signature and failure cases");
        if (args.length == 2) {
            byte[] actual = Files.readAllBytes(Path.of(args[0]));
            byte[] sig = Base64.getDecoder().decode(Files.readString(Path.of(args[1])).trim());
            byte[] pinned = Base64.getDecoder().decode(PUBLIC_SPKI);
            require(PrivateUpdateArtifact.verifyManifest(actual, sig, pinned), "actual enrolled manifest signature");
            actual[0] ^= 1;
            require(!PrivateUpdateArtifact.verifyManifest(actual, sig, pinned), "altered public manifest must fail");
            System.out.println("PASS: actual public v1.0.2+4 manifest verified using the APK-enrolled public key; modified byte rejected");
        }
    }
}
