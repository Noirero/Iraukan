package hiraukan;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.attribute.PosixFilePermission;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.UnrecoverableKeyException;
import java.security.cert.X509Certificate;
import java.util.HexFormat;
import java.util.Properties;
import java.util.Set;
import java.util.regex.Pattern;

public final class ProductionSigning {
    private static final String BETA = "c078bbb5af0d981625e1f05b52e0618c1111002c4ff2b2f11dc08a7bab702505";
    private static final String KIKOFLU = "b49fcc1a879b7dab15f223f7431dfbee447dbe268d1578fc549340c430ddc87f";
    private static final Pattern DEBUG = Pattern.compile("(?i)CN\\s*=\\s*Android\\s+Debug");

    // Only fixed codes may cross the signing boundary. Never chain provider exceptions.
    private static final class Failure extends IllegalArgumentException {
        Failure(String code) { super(code); }
    }

    static void checkCertificate(String actual, String expected, String subject) {
        if (BETA.equals(actual) || KIKOFLU.equals(actual) || DEBUG.matcher(subject).find()) {
            throw new Failure("CERT_REJECTED");
        }
        if (!actual.matches("[a-f0-9]{64}") || !actual.equalsIgnoreCase(expected)) {
            throw new Failure("CERT_MISMATCH");
        }
    }

    private static File external(File checkout, String path) throws Exception {
        File file = new File(path);
        if (!file.isAbsolute() || !file.isFile()) throw new IllegalArgumentException();
        file = file.getCanonicalFile();
        if (file.toPath().startsWith(checkout.getCanonicalFile().toPath())
                || !Set.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE)
                    .containsAll(Files.getPosixFilePermissions(file.toPath()))) {
            throw new IllegalArgumentException();
        }
        return file;
    }

    // No ambient key.properties, debug key or test key fallback.
    public static Properties load(File checkout, String path) {
        if (path == null) return null;
        try {
            Properties props = new Properties();
            try (InputStream in = Files.newInputStream(external(checkout, path).toPath())) {
                props.load(in);
            }
            for (String name : Set.of("storeFile", "storePassword", "keyAlias", "keyPassword", "certificateSha256")) {
                if (props.getProperty(name, "").isBlank()) throw new IllegalArgumentException();
            }
            File file = external(checkout, props.getProperty("storeFile"));
            props.setProperty("storeFile", file.getPath());
            KeyStore store;
            try {
                store = KeyStore.getInstance(file, props.getProperty("storePassword").toCharArray());
            } catch (IOException e) {
                // A failed integrity check can also mean damaged data.
                throw new Failure(e.getCause() instanceof UnrecoverableKeyException
                        ? "STORE_AUTH" : "STORE_FORMAT");
            } catch (java.security.KeyStoreException e) {
                throw new Failure("STORE_FORMAT");
            }
            if (!"PKCS12".equalsIgnoreCase(store.getType())) throw new Failure("STORE_FORMAT");
            String alias = props.getProperty("keyAlias");
            if (!store.containsAlias(alias)) throw new Failure("ALIAS_NOT_FOUND");
            try {
                if (!(store.getKey(alias, props.getProperty("keyPassword").toCharArray()) instanceof PrivateKey)) {
                    throw new Failure("NOT_PRIVATE_KEY");
                }
            } catch (UnrecoverableKeyException e) {
                throw new Failure("KEY_AUTH");
            }
            if (!(store.getCertificate(alias) instanceof X509Certificate cert)) throw new Failure("CERT_REJECTED");
            try {
                cert.checkValidity();
            } catch (java.security.cert.CertificateException e) {
                throw new Failure("CERT_REJECTED");
            }
            String actual = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(cert.getEncoded()));
            checkCertificate(actual, props.getProperty("certificateSha256"), cert.getSubjectX500Principal().getName());
            return props;
        } catch (Failure failure) {
            throw failure;
        } catch (Exception ignored) {
            throw new Failure("SIGNING_CONFIG");
        }
    }

    // Run the same checks before Flutter starts. Gradle still validates independently.
    public static void main(String[] args) {
        try {
            if (load(new File("."), System.getenv("HIRAUKAN_PROD_SIGNING_FILE")) == null) {
                throw new Failure("SIGNING_CONFIG");
            }
        } catch (Failure failure) {
            System.out.println(failure.getMessage());
            System.exit(1);
        }
    }
}
