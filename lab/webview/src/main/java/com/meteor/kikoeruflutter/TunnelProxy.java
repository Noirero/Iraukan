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

/** Lab only: opaque TLS, one literal destination, no DNS or alternate route. */
final class TunnelProxy {
    static final String HOST = "192.0.2.1";
    static final String ORIGIN = "https://" + HOST + ":8443";
    private final ServerSocket server;
    private final Set<Socket> sockets = new HashSet<>();
    final AtomicInteger denied = new AtomicInteger();
    private Network bound;
    private int port;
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

    synchronized void allow(Network network, boolean scriptless) {
        if (network == null || bound != null) throw new IllegalStateException();
        port = scriptless ? 8446 : 8443;
        bound = network;
    }

    synchronized void block() {
        generation++;
        bound = null;
        for (Socket socket : sockets) {
            // Abort live transfers rather than queuing a FIN behind unacknowledged data.
            try { socket.setSoLinger(true, 0); } catch (IOException ignored) {}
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
        int target = port;
        sockets.add(client);
        new Thread(() -> connect(client, lease, target), "lab-tunnel").start();
    }

    private void connect(Socket client, int lease, int target) {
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
            if (!header.toString("US-ASCII").startsWith("CONNECT " + HOST + ":" + target + " HTTP/1.1\r\n")) {
                denied.incrementAndGet();
                client.getOutputStream().write("HTTP/1.1 403 Denied\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
                return;
            }
            synchronized (this) {
                if (bound == null || lease != generation) return;
                remote = bound.getSocketFactory().createSocket();
                sockets.add(remote);
            }
            remote.connect(new InetSocketAddress(InetAddress.getByName(HOST), target), 5000);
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
