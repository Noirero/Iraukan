package com.meteor.kikoeruflutter;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.VpnService;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import com.wireguard.android.backend.GoBackend;
import com.wireguard.android.backend.Tunnel;
import com.wireguard.config.Config;
import com.wireguard.config.InetAddresses;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.Proxy;
import java.net.URL;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

import javax.net.ssl.HttpsURLConnection;

/** One worker owns the tunnel, routing, verification and vault across activities. */
final class VpnRuntime {
    private static VpnRuntime instance;
    static synchronized VpnRuntime get(Context context) {
        if (instance == null) instance = new VpnRuntime(context.getApplicationContext());
        return instance;
    }

    final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor();
    final Handler main = new Handler(Looper.getMainLooper());
    final VpnStore store;
    Consumer<Map<String, Object>> listener;
    private final Context app;
    private final ConnectivityManager cm;
    private GoBackend backend;
    private volatile Session session;
    private ScheduledFuture<?> heartbeat;
    private String failure = "interrupted";
    private String offSource;
    private volatile IraukanVpnService owner;
    private volatile HttpsURLConnection verification;
    private String ip, country;
    private long checked, verifiedAt;

    private VpnRuntime(Context app) {
        this.app = app;
        cm = app.getSystemService(ConnectivityManager.class);
        store = new VpnStore(app);
    }

    private final class Session extends ConnectivityManager.NetworkCallback implements Tunnel {
        final CountDownLatch available = new CountDownLatch(1);
        final Config config;
        volatile Network network;
        volatile boolean up;
        volatile boolean lost;

        Session(Config config) { this.config = config; }
        @Override public String getName() { return "Iraukan"; }
        @Override public void onStateChange(State state) {
            up = state == State.UP;
            if (!up) lost();
        }
        @Override public void onAvailable(Network candidate) {
            // Only API 26+ guarantees an initial link properties callback.
            if (Build.VERSION.SDK_INT < 26) {
                LinkProperties links = cm.getLinkProperties(candidate);
                if (links != null) onLinkPropertiesChanged(candidate, links);
            }
        }
        @Override public void onLinkPropertiesChanged(Network candidate, LinkProperties links) {
            if (network != null || lost) return;
            NetworkCapabilities caps = cm.getNetworkCapabilities(candidate);
            if (caps == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return;
            if (config.getInterface().getAddresses().stream().allMatch(address ->
                    links.getLinkAddresses().stream().anyMatch(a -> a.getAddress().equals(address.getAddress())))) {
                network = candidate;
                available.countDown();
            }
        }
        @Override public void onLost(Network old) {
            if (old.equals(network)) lost();
        }
        private void lost() {
            lost = true;
            available.countDown();
            worker.execute(() -> {
                if (this == session) fail("interrupted");
            });
        }

        boolean valid() {
            if (!up || lost || network == null || !network.equals(cm.getBoundNetworkForProcess())
                    || !network.equals(cm.getActiveNetwork()) || cm.getDefaultProxy() != null) return false;
            NetworkCapabilities caps = cm.getNetworkCapabilities(network);
            return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
                    && (Build.VERSION.SDK_INT < 30 || caps.getOwnerUid() == android.os.Process.myUid());
        }
    }

    /** Keep the process pinned to the lost Network until an explicit route
     * change. Android fails new sockets and DNS on a disconnected binding. */
    private void stop() throws Exception {
        DownloadNetwork.closeRoute();
        ip = country = null;
        if (heartbeat != null) heartbeat.cancel(false);
        Session old = session;
        if (old != null) {
            backend.setState(old, Tunnel.State.DOWN, null);
            cm.unregisterNetworkCallback(old);
            session = null;
        }
        IraukanVpnService.shutdown(app);
    }

    private void fail(String reason) {
        failure = reason;
        try { stop(); } catch (Exception | LinkageError e) { failure = "service"; }
        publish();
    }

    void arm(String id) throws Exception {
        offSource = null;
        owner = null;
        if (!store.required()) throw new VpnProfile.Invalid("storage");
        failure = "permission";
        stop();
        store.edit("connect", id, null, null);
    }

    void off() throws Exception {
        owner = null;
        stop();
        if (!cm.bindProcessToNetwork(null)) throw new VpnProfile.Invalid("service");
        store.require(false);
        failure = "interrupted";
    }

    // Only Android revocation and an explicit notification tap release the
    // guard outside Flutter. Ordinary network loss must still fail closed.
    void externalOff(IraukanVpnService service, Runnable finishBroadcast) {
        HttpsURLConnection pending = verification;
        Session current = session;
        // Notification broadcasts arrive on main. Start retiring Dart clients
        // before releasing the binding, without waiting on a UI or isolate.
        if (finishBroadcast != null && service != null && owner == service) {
            main.post(() -> {
                if (listener != null) listener.accept(Collections.singletonMap("state", "disconnecting"));
            });
        }
        worker.execute(() -> {
            try {
                // A cold receiver has no service or tunnel. It can clear the
                // interrupted intent marker, but never a newer connection.
                if (owner != service || (service == null && session != null)) return;
                off();
                offSource = finishBroadcast == null ? "revoked" : "notificationOff";
                publish();
            } catch (Exception | LinkageError e) {
                fail("service");
            } finally {
                if (finishBroadcast != null) finishBroadcast.run();
            }
        });
        if (service != null && owner == service) {
            if (current != null) current.available.countDown();
            if (pending != null) {
                try { pending.disconnect(); } catch (RuntimeException ignored) { /* teardown already queued */ }
            }
        }
    }

    void startService() throws Exception {
        IraukanVpnService.start(app);
        owner = IraukanVpnService.current();
    }

    void connect() {
        try {
            if (!store.required() || VpnService.prepare(app) != null) {
                fail("permission");
                return;
            }
            Config config = store.selected();
            // Dart pools and Media3 are already stopped. The protected WG
            // transport must be created without the previous (dead) binding.
            if (!cm.bindProcessToNetwork(null)) throw new VpnProfile.Invalid("service");
            if (backend == null) backend = new GoBackend(app);
            startService();
            if (owner.stopping) return;
            Session next = new Session(config);
            cm.registerDefaultNetworkCallback(next);
            session = next;
            backend.setState(next, Tunnel.State.UP, config);
            if (owner.stopping) return;
            if (!next.available.await(8, TimeUnit.SECONDS) || next.lost || next.network == null
                    || !cm.bindProcessToNetwork(next.network) || !next.valid())
                throw new VpnProfile.Invalid("route");
            check();
            if (session == next && !owner.stopping) {
                owner.verified();
                heartbeat = worker.scheduleWithFixedDelay(() -> {
                    if (session == next) {
                        check();
                        publish();
                    }
                }, 60, 60, TimeUnit.SECONDS);
            }
        } catch (VpnProfile.Invalid e) {
            fail(e.getMessage());
        } catch (Exception | LinkageError e) {
            fail("service");
        }
    }

    void check() {
        ip = country = null;
        HttpsURLConnection connection = null;
        try {
            boolean required = store.required();
            if (required && (session == null || !session.valid())) {
                fail("interrupted");
                return;
            }
            Network network = required ? session.network : cm.getActiveNetwork();
            long before = required ? backend.getStatistics(session).totalRx() : 0;
            URL url = new URL("https://www.cloudflare.com/cdn-cgi/trace");
            connection = (HttpsURLConnection) network.openConnection(url, Proxy.NO_PROXY);
            if (required) verification = connection;
            if (required && owner.stopping) return;
            connection.setUseCaches(false);
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout(8000);
            connection.setReadTimeout(8000);
            connection.setRequestProperty("Connection", "close");
            if (connection.getResponseCode() != 200) throw new VpnProfile.Invalid("check");
            String address = null, location = null;
            try (BufferedReader in = new BufferedReader(new InputStreamReader(connection.getInputStream()))) {
                String line;
                while ((line = in.readLine()) != null) {
                    if (line.startsWith("ip=")) address = line.substring(3);
                    if (line.matches("loc=[A-Z]{2}")) location = line.substring(4);
                }
            }
            if (address == null || location == null || InetAddresses.parse(address).isAnyLocalAddress()
                    || !network.equals(cm.getActiveNetwork())
                    || (required && (!session.valid() || backend.getStatistics(session).totalRx() <= before)))
                throw new VpnProfile.Invalid("check");
            ip = address;
            country = location;
            checked = System.currentTimeMillis();
            verifiedAt = SystemClock.elapsedRealtime();
        } catch (Exception | LinkageError e) {
            if (store.required()) fail("check");
            else failure = "check";
        } finally {
            verification = null;
            if (connection != null) connection.disconnect();
        }
    }

    Map<String, Object> snapshot() {
        if (owner != null && owner.stopping) return Collections.singletonMap("state", "disconnecting");
        Map<String, Object> state = new HashMap<>();
        boolean required = store.required();
        boolean connected = required && session != null && session.valid()
                && ip != null && SystemClock.elapsedRealtime() - verifiedAt < 90000;
        state.put("state", !required ? "off" : connected ? "connected" : "failed");
        if (offSource != null && !required) state.put(offSource, true);
        if (!connected && required) state.put("reason", session == null ? failure : "interrupted");
        if (ip != null && (connected || !required)) {
            state.put("ip", ip);
            state.put("country", country);
            state.put("checked", checked);
        } else if (!required && "check".equals(failure)) state.put("reason", "check");
        try { store.describe(state); }
        catch (Exception e) { state.put("problem", "storage"); }
        return state;
    }

    private void publish() {
        Map<String, Object> state = snapshot();
        main.post(() -> { if (listener != null) listener.accept(state); });
    }
}
