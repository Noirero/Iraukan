package com.meteor.kikoeruflutter;

import android.net.DnsResolver;
import android.net.Network;
import android.os.CancellationSignal;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicInteger;

/** Lab only: opaque TLS, exact fixture origins, VPN-scoped DNS and pinned answers. */
final class TunnelProxy {
    static final String HOST = "v4.lab.test";
    static final String ORIGIN = "https://" + HOST + ":8446";
    private final ServerSocket server;
    private final Set<Socket> sockets = new HashSet<>();
    private final Set<CancellationSignal> queries = new HashSet<>();
    final Set<String> noIPv4 = ConcurrentHashMap.newKeySet();
    final AtomicInteger denied = new AtomicInteger();
    private Network bound;
    private boolean forceReset;
    private boolean paused;
    private int held;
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

    synchronized boolean blocked() { return bound == null && sockets.isEmpty() && queries.isEmpty(); }

    synchronized void allow(Network network, boolean reset) {
        if (network == null || bound != null) throw new IllegalStateException();
        forceReset = reset;
        held = 0;
        noIPv4.clear();
        bound = network;
    }

    // Soft deadline: wait on new CONNECTs, without replaying a request or
    // tearing down an established stream. The hard deadline revokes the lease.
    synchronized int pauseNew(boolean pause) {
        paused = pause && bound != null;
        if (!paused) notifyAll();
        return held;
    }

    private synchronized boolean admitted(int lease) throws IOException {
        if (paused) held++;
        while (paused && lease == generation) {
            try { wait(); } catch (InterruptedException e) { throw new IOException(e); }
        }
        return bound != null && lease == generation;
    }

    synchronized void block() {
        generation++;
        bound = null;
        pauseNew(false);
        for (CancellationSignal query : queries) query.cancel();
        queries.clear();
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

    // Use a typed query on the verified network. AAAA is for lab controls only.
    static List<InetAddress> resolve(Network network, String host, int type,
                                     CancellationSignal cancel) throws IOException {
        CompletableFuture<List<InetAddress>> result = new CompletableFuture<>();
        DnsResolver.getInstance().query(network, host, type,
                DnsResolver.FLAG_NO_CACHE_LOOKUP | DnsResolver.FLAG_NO_CACHE_STORE | DnsResolver.FLAG_NO_RETRY,
                Runnable::run, cancel, new DnsResolver.Callback<List<InetAddress>>() {
                    @Override public void onAnswer(List<InetAddress> addresses, int code) {
                        if (code == 0) result.complete(addresses);
                        else result.completeExceptionally(new IOException());
                    }
                    @Override public void onError(DnsResolver.DnsException e) {
                        result.completeExceptionally(e);
                    }
                });
        try {
            return result.get(4, TimeUnit.SECONDS);
        } catch (InterruptedException | ExecutionException | TimeoutException e) {
            cancel.cancel();
            throw new IOException(e);
        }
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
            if (!first.matches("CONNECT (v[46]|mix|t[46]-[a-z]+-[0-9]{1,5})\\.lab\\.test:8446 HTTP/1\\.1")) {
                if (first.startsWith("CONNECT blocked4.lab.test:8446 ")) denied.getAndUpdate(x -> x | 1);
                if (first.startsWith("CONNECT blocked6.lab.test:8446 ")) denied.getAndUpdate(x -> x | 2);
                client.getOutputStream().write("HTTP/1.1 403 Denied\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
                return;
            }
            String host = first.substring(8, first.indexOf(':'));
            Network network;
            CancellationSignal query = new CancellationSignal();
            synchronized (this) {
                if (!admitted(lease)) return;
                network = bound;
                queries.add(query);
            }
            // Do not hold the shutdown lock across DNS. A stale response cannot open a socket.
            List<InetAddress> answers;
            try {
                answers = resolve(network, host, DnsResolver.TYPE_A, query);
            } finally {
                synchronized (this) { queries.remove(query); }
            }
            if (answers.isEmpty()) {
                synchronized (this) {
                    if (lease == generation) noIPv4.add(host);
                }
                client.getOutputStream().write("HTTP/1.1 403 No IPv4\r\n\r\n".getBytes(StandardCharsets.US_ASCII));
                return;
            }
            InetAddress address = answers.get(0);
            if (!(address instanceof Inet4Address) || !"192.0.2.1".equals(address.getHostAddress())) return;
            synchronized (this) {
                if (!admitted(lease) || bound != network) return;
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
