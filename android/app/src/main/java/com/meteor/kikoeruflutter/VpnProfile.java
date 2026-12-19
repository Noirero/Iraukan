package com.meteor.kikoeruflutter;

import com.wireguard.config.BadConfigException;
import com.wireguard.config.Config;
import com.wireguard.config.InetAddresses;
import com.wireguard.config.InetEndpoint;
import com.wireguard.config.Interface;
import com.wireguard.config.Peer;

import java.io.BufferedReader;
import java.io.StringReader;
import java.net.Inet4Address;
import java.net.Inet6Address;
import java.net.InetAddress;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

/** Only these fixed codes may cross the channel, never WireGuard parser errors. */
final class VpnProfile {
    static final int MAX_BYTES = 65536;

    static final class Invalid extends Exception {
        Invalid(String code) { super(code); }
    }

    static String label(String text) throws Invalid {
        String name = text.trim();
        if (name.isEmpty() || name.length() > 80 || name.matches("(?s).*[=\\p{Cntrl}].*")
                || name.matches(".*[A-Za-z0-9+/]{43}.*")) throw new Invalid("label");
        return name;
    }

    private static boolean invalidAddress(InetAddress address) {
        return address.isLoopbackAddress() || address.isAnyLocalAddress() || address.isMulticastAddress();
    }

    static Config parse(String text, String packageId) throws Invalid {
        if (text.isEmpty() || text.length() > MAX_BYTES) throw new Invalid("format");
        // wg-quick permits repeated sections/last-value-wins. Never guess which
        // peer, endpoint or private key the user intended to import.
        int section = 0;
        Set<String> fields = new HashSet<>();
        for (String raw : text.split("\\r?\\n")) {
            String line = raw.split("#", 2)[0].trim().toLowerCase(Locale.ROOT);
            if (line.isEmpty()) continue;
            if (line.equals("[interface]") && section == 0) section = 1;
            else if (line.equals("[peer]") && section == 1) section = 2;
            else {
                int eq = line.indexOf('=');
                if (section == 0 || eq <= 0 || line.startsWith("[")) throw new Invalid("format");
                String field = line.substring(0, eq).trim();
                if (!fields.add(field)) throw new Invalid("format");
                if (field.equals("endpoint") && (line.contains("@") || line.contains("%")))
                    throw new Invalid("endpoint");
                // InetNetwork treats a negative prefix like an omitted mask.
                if (line.contains("/-") && (field.equals("address") || field.equals("allowedips")))
                    throw new Invalid(field.equals("address") ? "address" : "routes");
            }
        }
        if (section != 2) throw new Invalid("format");
        try {
            Config parsed = Config.parse(new BufferedReader(new StringReader(text)));
            Interface iface = parsed.getInterface();
            if (parsed.getPeers().size() != 1 || !iface.getIncludedApplications().isEmpty()
                    || !iface.getExcludedApplications().isEmpty()) throw new Invalid("routes");
            Peer peer = parsed.getPeers().get(0);
            byte[] zero = new byte[32];
            if (Arrays.equals(iface.getKeyPair().getPrivateKey().getBytes(), zero)
                    || Arrays.equals(peer.getPublicKey().getBytes(), zero)
                    || peer.getPreSharedKey().map(key -> Arrays.equals(key.getBytes(), zero)).orElse(false))
                throw new Invalid("key");
            InetEndpoint endpoint = peer.getEndpoint().orElseThrow(() -> new Invalid("endpoint"));
            if (endpoint.getPort() == 0 || endpoint.getHost() == null) throw new Invalid("endpoint");
            // A hostname would need DNS before the tunnel exists.
            try {
                if (invalidAddress(InetAddresses.parse(endpoint.getHost().replace("[", "").replace("]", ""))))
                    throw new Invalid("endpoint");
            } catch (Exception e) {
                throw new Invalid("endpoint");
            }
            if (iface.getAddresses().stream().noneMatch(a -> a.getAddress() instanceof Inet4Address)
                    || iface.getAddresses().stream().anyMatch(a -> invalidAddress(a.getAddress())))
                throw new Invalid("address");
            if (iface.getDnsServers().isEmpty() || !iface.getDnsSearchDomains().isEmpty()
                    || iface.getDnsServers().stream().anyMatch(VpnProfile::invalidAddress))
                throw new Invalid("dns");
            boolean ipv6 = iface.getAddresses().stream().anyMatch(a -> a.getAddress() instanceof Inet6Address)
                    || iface.getDnsServers().stream().anyMatch(a -> a instanceof Inet6Address);
            ipv6 |= peer.getAllowedIps().stream().anyMatch(a -> a.getAddress() instanceof Inet6Address);
            if (peer.getAllowedIps().stream().noneMatch(a -> a.getMask() == 0
                    && a.getAddress() instanceof Inet4Address && a.getAddress().isAnyLocalAddress())
                    || (ipv6 && peer.getAllowedIps().stream().noneMatch(a -> a.getMask() == 0
                    && a.getAddress() instanceof Inet6Address && a.getAddress().isAnyLocalAddress())))
                throw new Invalid("routes");
            Interface.Builder local = new Interface.Builder().setKeyPair(iface.getKeyPair())
                    .addAddresses(iface.getAddresses()).addDnsServers(iface.getDnsServers())
                    .includeApplication(packageId);
            if (iface.getMtu().isPresent()) local.setMtu(iface.getMtu().get());
            if (iface.getListenPort().isPresent()) local.setListenPort(iface.getListenPort().get());
            return new Config.Builder().setInterface(local.build()).addPeer(peer).build();
        } catch (Invalid e) {
            throw e;
        } catch (BadConfigException e) {
            switch (e.getLocation()) {
                case PRIVATE_KEY: case PUBLIC_KEY: case PRE_SHARED_KEY: throw new Invalid("key");
                case ENDPOINT: throw new Invalid("endpoint");
                case ADDRESS: throw new Invalid("address");
                case DNS: throw new Invalid("dns");
                case ALLOWED_IPS: throw new Invalid("routes");
                default: throw new Invalid("format");
            }
        } catch (Exception e) {
            throw new Invalid("format");
        }
    }
}
