package hiraukan;

import java.io.File;

public final class ProductionSigningTest {
    static void reject(String name, Runnable action) {
        try {
            action.run();
            throw new AssertionError(name);
        } catch (IllegalArgumentException expected) {
            System.out.println("Rejected: " + name);
        }
    }

    public static void main(String[] args) {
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
