package com.meteor.kikoeruflutter;

import android.net.Network;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

/** Lab only: opaque TLS, exact fixture origins, VPN-scoped DNS and pinned answers. */
final class TunnelProxy {
    static final String HOST = "v4.lab.test";
    static final String ORIGIN = "https://" + HOST + ":8446";
    private final ServerSocket server;
    private final Set<Socket> sockets = new HashSet<>();
    final AtomicInteger denied = new AtomicInteger();
    private Network bound;
    private boolean forceReset;
    private int generation;

    TunnelProxy() throws IOException {
        server = new ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"));
        new Thread(() -> {
            try {
                while (!server.isClosed()) accept(server.accept());
            } catch (IOException ignored) {
                block();
            }
        }, "lab-connect").start();
    }

    String address() { return "http://127.0.0.1:" + server.getLocalPort(); }

    synchronized boolean blocked() { return bound == null && sockets.isEmpty(); }

    synchronized void allow(Network network, boolean reset) {
        if (network == null || bound != null) throw new IllegalStateException();
        forceReset = reset;
        bound = network;
    }

    synchronized void block() {
        generation++;
        bound = null;
        for (Socket socket : sockets) {
            // Abort live transfers rather than queuing a FIN behind unacknowledged data.
            if (forceReset) {
                try { socket.setSoLinger(true, 0); } catch (IOException ignored) {}
            }
            close(socket);
            if (!socket.isClosed()) throw new IllegalStateException("socket_close");
        }
        sockets.clear();
    }

    private static void close(Socket s) {
        try { s.close(); } catch (IOException ignored) {}
    }

    private synchronized void accept(Socket client) {
        if (bound == null || sockets.size() >= 48) {
            close(client);
            return;
        }
        int lease = generation;
        sockets.add(client);
        new Thread(() -> connect(client, lease), "lab-tunnel").start();
    }

    private void connect(Socket client, int lease) {
        Socket remote = null;
        try {
            client.setSoTimeout(10000);
            InputStream in = client.getInputStream();
            ByteArrayOutputStream header = new ByteArrayOutputStream();
            int last = 0;
            while (last != 0x0d0a0d0a) {
                int b = in.read();
                if (b < 0 || header.size() >= 8192) return;
                header.write(b);
                last = (last << 8) | b;
            }
            String first = header.toString("US-ASCII").split("\r\n", 2)[0];
            if (!first.matches("CONNECT (v[46]|t[46]-[a-z]+-[0-9]{1,5})\\.lab\\.test:8446 HTTP/1\\.1")) {
                if (first.startsWith("CONNECT blocked4.lab.test:8446 ")) denied.getAndUpdate(x -> x | 1);
                if (first.startsWith("CONNECT blocked6.lab.test:8446 ")) denied.getAndUpdate(x -> x | 2);
                client.getOutputStream().write("HTTP/1.1 403 Denied\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
                return;
            }
            String host = first.substring(8, first.indexOf(':'));
            Network network;
            synchronized (this) {
                if (bound == null || lease != generation) return;
                network = bound;
            }
            // Do not hold the shutdown lock across DNS. A stale response cannot open a socket.
            InetAddress address = network.getByName(host);
            String pin = host.charAt(1) == '6' ? "2001:db8:99::1" : "192.0.2.1";
            if (!address.equals(InetAddress.getByName(pin))) throw new IOException();
            synchronized (this) {
                if (bound != network || lease != generation) return;
                remote = network.getSocketFactory().createSocket();
                sockets.add(remote);
            }
            remote.connect(new InetSocketAddress(address, 8446), 5000);
            client.setSoTimeout(0);
            client.getOutputStream().write("HTTP/1.1 200 Connection established\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
            Socket upstream = remote;
            new Thread(() -> relay(client, upstream), "lab-upload").start();
            relay(upstream, client);
        } catch (IOException ignored) {
            // Revoking the lease interrupts both accepted and connecting sockets.
        } finally {
            close(client);
            if (remote != null) close(remote);
            synchronized (this) {
                sockets.remove(client);
                sockets.remove(remote);
            }
        }
    }

    private static void relay(Socket from, Socket to) {
        try {
            from.getInputStream().transferTo(to.getOutputStream());
        } catch (IOException ignored) {
            // No retries.
        } finally {
            close(from);
            close(to);
        }
    }
}
