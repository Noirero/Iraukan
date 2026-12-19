package com.meteor.kikoeruflutter;

import com.wireguard.config.Config;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;

/** Run with the Android API stubs and the classes.jar from the tunnel AAR. */
public final class VpnProfileTest {
    private static final String PACKAGE = "example.fixture";
    private static int checks;

    private static String dummy(int value) {
        byte[] bytes = new byte[32];
        Arrays.fill(bytes, (byte) value);
        return Base64.getEncoder().encodeToString(bytes);
    }

    private static void check(boolean ok) {
        if (!ok) throw new AssertionError("Check " + (checks + 1));
        checks++;
    }

    private static void reject(String text, String reason) throws Exception {
        try {
            VpnProfile.parse(text, PACKAGE);
            throw new AssertionError("Accepted " + reason);
        } catch (VpnProfile.Invalid e) {
            check(reason.equals(e.getMessage()) && e.getCause() == null);
        }
    }

    public static void main(String[] args) throws Exception {
        String key = dummy(7);
        String valid = "[Interface]\nPrivateKey = " + key
                + "\nAddress = 10.2.0.2/32\nDNS = 10.2.0.1\n[Peer]\nPublicKey = " + dummy(9)
                + "\nPresharedKey = " + dummy(3)
                + "\nEndpoint = 192.0.2.1:51820\nAllowedIPs = 0.0.0.0/0, ::/0\n";
        Config parsed = VpnProfile.parse(valid, PACKAGE);
        check(parsed.getInterface().getIncludedApplications().equals(Collections.singleton(PACKAGE)));
        check(parsed.getPeers().size() == 1 && parsed.getPeers().get(0).getPreSharedKey().isPresent());
        check(VpnProfile.label("  日本  ").equals("日本"));
        reject("", "format");
        reject(valid.replace(key, "broken"), "key");
        reject(valid.replace(key, dummy(0)), "key");
        reject(valid.replace("PrivateKey = " + key, ""), "key");
        reject(valid.replace(dummy(3), "broken"), "key");
        reject(valid.replace("DNS = 10.2.0.1", ""), "dns");
        reject(valid.replace("Address = 10.2.0.2/32", ""), "address");
        reject(valid.replace("10.2.0.2/32", "10.2.0.2/-1"), "address");
        reject(valid.replace("10.2.0.2/32", "127.0.0.1/32"), "address");
        reject(valid.replace("10.2.0.1", "0.0.0.0"), "dns");
        reject(valid.replace("192.0.2.1", "user@192.0.2.1"), "endpoint");
        reject(valid.replace("192.0.2.1", "127.0.0.1"), "endpoint");
        reject(valid.replace("192.0.2.1", "outside.invalid"), "endpoint");
        reject(valid.replace("Endpoint = 192.0.2.1:51820", ""), "endpoint");
        reject(valid.replace("0.0.0.0/0", "10.0.0.0/8"), "routes");
        reject(valid.replace("::/0", "2001:db8::/32"), "routes");
        reject(valid.replace("[Peer]", "ExcludedApplications = " + PACKAGE + "\n[Peer]"), "routes");
        reject(valid + "[Peer]\n", "format");
        reject(valid + "PublicKey = " + dummy(5), "format");
        try {
            VpnProfile.label(key);
            throw new AssertionError("Key accepted as a label");
        } catch (VpnProfile.Invalid e) { check(e.getMessage().equals("label")); }
        System.out.println(checks + " profile checks passed");
    }
}
