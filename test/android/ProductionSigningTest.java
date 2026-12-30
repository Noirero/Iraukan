package hiraukan;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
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

    // Reprotect only the existing public test entry in memory. No key generation
    // or file output. The production certificate checks below still reject Beta.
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
        var bytes = new ByteArrayOutputStream();
        beta.store(bytes, storePassword);
        byte[] encoded = bytes.toByteArray();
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
        reject("empty pin", () -> ProductionSigning.checkCertificate(fixture, "", "CN=Sample"));
        ProductionSigning.checkCertificate(fixture, fixture.toUpperCase(), "CN=Sample");
    }
}
