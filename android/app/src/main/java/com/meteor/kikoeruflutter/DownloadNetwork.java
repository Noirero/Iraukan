package com.meteor.kikoeruflutter;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Build;
import android.os.Process;
import android.system.OsConstants;

import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Semaphore;

/** The app stays pinned to WireGuard. Only the download WebView and its file
 * client use this local CONNECT endpoint. TLS terminates at the real site. */
class DownloadNetwork implements AutoCloseable {
    private static DownloadNetwork instance;
    private final IraukanVpnService owner;
    private final ConnectivityManager cm;
    private final ServerSocket listener;
    private final ExecutorService workers = Executors.newCachedThreadPool();
    private final Semaphore slots = new Semaphore(32);
    private final Set<Socket> sockets = ConcurrentHashMap.newKeySet();

    static synchronized int port(Context context) throws IOException {
        ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
        IraukanVpnService vpn = IraukanVpnService.current();
        if (vpn == null) {
            // Unbound Android default includes the user's external VPN.
            if (cm.getBoundNetworkForProcess() != null) throw new IOException();
            return 0;
        }
        if (Build.VERSION.SDK_INT < 29 || cm.getBoundNetworkForProcess() == null) {
            throw new IOException();
        }
        if (instance == null) instance = new DownloadNetwork(vpn, cm);
        if (instance.owner != vpn || instance.listener.isClosed()) throw new IOException();
        return instance.localPort();
    }

    static synchronized void closeRoute() {
        if (instance == null) return;
        instance.close();
        instance = null;
    }

    @Override public void close() {
        try { listener.close(); } catch (IOException ignored) {}
        for (Socket socket : sockets) close(socket);
        workers.shutdownNow();
    }

    int localPort() { return listener.getLocalPort(); }

    DownloadNetwork(IraukanVpnService vpn, ConnectivityManager cm) throws IOException {
        this.owner = vpn;
        this.cm = cm;
        listener = new ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"));
        workers.execute(() -> {
            try {
                while (!listener.isClosed()) {
                    Socket client = listener.accept();
                    if (!slots.tryAcquire()) { close(client); continue; }
                    try { workers.execute(() -> connect(client)); }
                    catch (RuntimeException e) { close(client); slots.release(); }
                }
            } catch (IOException ignored) {
                try { listener.close(); } catch (IOException ignoredAgain) {}
            }
        });
    }

    static String target(String line) {
        if (!line.matches("CONNECT [A-Za-z0-9.-]+:443 HTTP/1\\.[01]")) return null;
        return DownloadOrigin.host("https://" + line.split(" ")[1] + "/");
    }

    private static String request(InputStream input) throws IOException {
        StringBuilder header = new StringBuilder();
        for (int i = 0; i < 8192; i++) {
            int b = input.read();
            if (b < 0) break;
            header.append((char) b);
            if (b == '\n' && i >= 3 && header.substring(i - 3).equals("\r\n\r\n")) {
                String host = target(header.substring(0, header.indexOf("\r\n")));
                if (host != null) return host;
                break;
            }
        }
        throw new IOException();
    }

    static boolean physical(boolean vpn, boolean notVpn, boolean internet, boolean validated) {
        return !vpn && notVpn && internet && validated;
    }

    @SuppressWarnings("deprecation")
    private Network outside() throws IOException {
        if (IraukanVpnService.current() != owner || listener.isClosed()) throw new IOException();
        Network metered = null;
        for (Network network : cm.getAllNetworks()) {
            NetworkCapabilities caps = cm.getNetworkCapabilities(network);
            if (caps != null && physical(caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN),
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))) {
                if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)) return network;
                metered = network;
            }
        }
        if (metered != null) return metered;
        throw new IOException();
    }

    Socket dial(String host) throws IOException {
        Network network = outside();
        for (InetAddress ip : network.getAllByName(host)) {
            if (ip.isAnyLocalAddress() || ip.isLoopbackAddress() || ip.isSiteLocalAddress()
                    || ip.isLinkLocalAddress() || ip.isMulticastAddress()
                    || (ip.getAddress().length == 16 && (ip.getAddress()[0] & 0xfe) == 0xfc)) continue;
            try {
                return connectOutside(network, new InetSocketAddress(ip, 443));
            } catch (IOException ignored) { /* Try the next address on this network. */ }
        }
        throw new IOException();
    }

    final Socket connectOutside(Network network, InetSocketAddress address) throws IOException {
        Socket upstream = new Socket();
        sockets.add(upstream);
        try {
            // Android's Socket constructs its file descriptor lazily.
            upstream.getReuseAddress();
            if (listener.isClosed() || owner != IraukanVpnService.current()
                    || !owner.protect(upstream)) throw new IOException();
            network.bindSocket(upstream);
            upstream.connect(address, 10000);
            return upstream;
        } catch (IOException | RuntimeException e) {
            sockets.remove(upstream);
            close(upstream);
            throw e;
        }
    }

    private void connect(Socket client) {
        sockets.add(client);
        try (Socket incoming = client) {
            // A loopback port is visible to other apps. Require our own UID
            // before opening a socket outside this app's tunnel.
            if (Build.VERSION.SDK_INT < 29 || cm.getConnectionOwnerUid(OsConstants.IPPROTO_TCP,
                    (InetSocketAddress) incoming.getRemoteSocketAddress(),
                    (InetSocketAddress) incoming.getLocalSocketAddress()) != Process.myUid()) return;
            incoming.setSoTimeout(10000);
            Socket upstream = dial(request(incoming.getInputStream()));
            try (Socket remote = upstream) {
                // A GET may send nothing after the request while the response
                // streams for minutes. Only the upstream read bounds that wait.
                incoming.setSoTimeout(0);
                remote.setSoTimeout(120000);
                incoming.getOutputStream().write("HTTP/1.1 200 Connection Established\r\n\r\n"
                        .getBytes(StandardCharsets.US_ASCII));
                workers.execute(() -> copy(incoming, remote));
                copy(remote, incoming);
            } finally { sockets.remove(upstream); }
        } catch (IOException | RuntimeException ignored) {
            // Neither CONNECT targets nor browser requests belong in logs.
        } finally {
            sockets.remove(client);
            slots.release();
        }
    }

    private static void copy(Socket from, Socket to) {
        try {
            byte[] buffer = new byte[32768];
            int n;
            while ((n = from.getInputStream().read(buffer)) != -1) {
                to.getOutputStream().write(buffer, 0, n);
            }
        } catch (IOException ignored) {
        } finally { close(to); }
    }

    private static void close(Socket socket) {
        try { socket.close(); } catch (IOException ignored) {}
    }
}
