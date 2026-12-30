package hiraukan;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.UnrecoverableKeyException;
import java.util.Base64;
import java.util.UUID;
import java.util.regex.Pattern;

public final class ProductionSigningTest {
    static void reject(String name, Runnable action) {
        try {
            action.run();
            throw new AssertionError(name);
        } catch (IllegalArgumentException expected) {
            System.out.println("Rejected: " + name);
        }
    }

    // Only the existing public test fixture, never a production key.
    static void testPasswords() throws Exception {
        var fixture = Files.readAllBytes(Path.of(".github/test-signing/hiraukan-test-key.jks.b64"));
        var password = Pattern.compile("storePassword = \"([^\"]+)\"")
                .matcher(Files.readString(Path.of("android/app/build.gradle.kts")));
        if (!password.find()) throw new AssertionError("Missing public test fixture password");
        var beta = KeyStore.getInstance("PKCS12");
        char[] original = password.group(1).toCharArray();
        beta.load(new ByteArrayInputStream(Base64.getMimeDecoder().decode(fixture)), original);
        String alias = "hiraukan-test";
        var entry = beta.getKey(alias, original);
        char[] storePassword = UUID.randomUUID().toString().toCharArray();
        char[] keyPassword = UUID.randomUUID().toString().toCharArray();
        beta.setKeyEntry(alias, entry, keyPassword, beta.getCertificateChain(alias));
        beta.setCertificateEntry("certificate-only", beta.getCertificate(alias));
        var bytes = new ByteArrayOutputStream();
        beta.store(bytes, storePassword);
        byte[] encoded = bytes.toByteArray();
        testDiagnostics(encoded, alias, new String(storePassword), new String(keyPassword));
        try {
            beta.load(new ByteArrayInputStream(encoded), keyPassword);
            throw new AssertionError("Accepted wrong store password");
        } catch (IOException expected) {
            System.out.println("Rejected: wrong PKCS12 store password");
        }
        beta.load(new ByteArrayInputStream(encoded), storePassword);
        try {
            beta.getKey(alias, storePassword);
            throw new AssertionError("Accepted wrong key password");
        } catch (UnrecoverableKeyException expected) {
            System.out.println("Rejected: wrong PKCS12 key password");
        }
        var signer = Signature.getInstance("SHA256withRSA");
        signer.initSign((PrivateKey) beta.getKey(alias, keyPassword));
        byte[] message = "Hiraukan signing fixture".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        signer.update(message);
        byte[] signature = signer.sign();
        signer.initVerify(beta.getCertificate(alias));
        signer.update(message);
        if (!signer.verify(signature)) throw new AssertionError("Invalid fixture signature");
        System.out.println("Verified PKCS12 signature with distinct passwords");
    }

    private static void expectCode(String code, Runnable check) {
        try {
            check.run();
            throw new AssertionError("Expected " + code);
        } catch (IllegalArgumentException e) {
            if (!code.equals(e.getMessage()) || e.getCause() != null) {
                throw new AssertionError("Expected sanitized " + code);
            }
        }
    }

    private static void testDiagnostics(byte[] encoded, String alias, String store, String key) throws Exception {
        Path dir = Files.createTempDirectory("public-fixture-");
        Path p12 = dir.resolve("test.p12");
        Path config = dir.resolve("test.properties");
        try {
            var mode = PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------"));
            Files.createFile(config, mode);
            Files.createFile(p12, mode);
            Files.write(p12, encoded);
            Runnable load = () -> ProductionSigning.load(new File("."), config.toString());
            for (String[] row : new String[][]{
                    {"STORE_AUTH", alias, "incorrect", key},
                    {"STORE_AUTH", alias, key, store},
                    {"KEY_AUTH", alias, store, "incorrect"},
                    {"ALIAS_NOT_FOUND", "missing", store, key},
                    {"NOT_PRIVATE_KEY", "certificate-only", store, key},
                    {"CERT_REJECTED", alias, store, key}
            }) {
                Files.writeString(config, "storeFile=" + p12 + "\nkeyAlias=" + row[1]
                        + "\nstorePassword=" + row[2] + "\nkeyPassword=" + row[3]
                        + "\ncertificateSha256=" + "a".repeat(64) + "\n");
                expectCode(row[0], load);
            }
            Files.write(p12, java.util.Arrays.copyOf(encoded, encoded.length - 12));
            expectCode("STORE_FORMAT", load);
            Files.setPosixFilePermissions(config, PosixFilePermissions.fromString("rw-r--r--"));
            expectCode("SIGNING_CONFIG", load);
        } finally {
            Files.deleteIfExists(config);
            Files.deleteIfExists(p12);
            Files.deleteIfExists(dir);
        }
    }

    public static void main(String[] args) throws Exception {
        testPasswords();
        String fixture = "a".repeat(64);
        String beta = "c078bbb5af0d981625e1f05b52e0618c1111002c4ff2b2f11dc08a7bab702505";
        String kiko = "b49fcc1a879b7dab15f223f7431dfbee447dbe268d1578fc549340c430ddc87f";
        if (ProductionSigning.load(new File("."), null) != null) throw new AssertionError("enabled");
        reject("relative store", () -> ProductionSigning.load(new File("."), "key.properties"));
        reject("Beta", () -> ProductionSigning.checkCertificate(beta, beta, "CN=Test"));
        reject("KikoFlu", () -> ProductionSigning.checkCertificate(kiko, kiko, "CN=Old"));
        reject("debug", () -> ProductionSigning.checkCertificate(fixture, fixture, "C=US,CN=Android Debug"));
        reject("different pin", () -> ProductionSigning.checkCertificate(fixture, "b".repeat(64), "CN=Sample"));
        expectCode("CERT_MISMATCH", () -> ProductionSigning.checkCertificate(fixture, "b".repeat(64), "CN=Sample"));
        reject("empty pin", () -> ProductionSigning.checkCertificate(fixture, "", "CN=Sample"));
        ProductionSigning.checkCertificate(fixture, fixture.toUpperCase(), "CN=Sample");
    }
}
