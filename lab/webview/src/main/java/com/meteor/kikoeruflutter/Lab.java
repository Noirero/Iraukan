package com.meteor.kikoeruflutter;

import android.app.Activity;
import android.content.pm.ActivityInfo;
import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.net.ConnectivityManager;
import android.net.DnsResolver;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.Uri;
import android.net.VpnService;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Message;
import android.os.SystemClock;
import android.util.Log;
import android.view.MotionEvent;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.webkit.Profile;
import androidx.webkit.ProxyConfig;
import androidx.webkit.ProxyController;
import androidx.webkit.WebStorageCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;

import java.io.File;
import java.io.FileOutputStream;
import java.io.PrintStream;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Future;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Standalone emulator probe. No intents, inputs or URLs from the product. */
public final class Lab extends Activity {
    private static final String TAG = "HiraukanLab";
    private static final AtomicBoolean started = new AtomicBoolean();
    private static final String ORIGIN = TunnelProxy.ORIGIN;
    private static final String NO_IPV4 = "Tujuan tidak memiliki alamat IPv4. Halaman diblokir.";
    private TextView domain;
    private Button back, close;
    private LinearLayout root;
    private VpnRuntime vpn;
    private TunnelProxy proxy;
    private volatile boolean foreground, focused, rotated, closed = true;
    private volatile String title = "", phase = "startup";
    private volatile boolean popup, download, scheme, cleartext, outside;
    private volatile boolean refusedRedirect, deadlineExpired;
    private volatile long blockedAt, closedAt;
    private volatile String visibleHost;
    private WebView view;
    private Profile profile;

    private static volatile PrintStream observer;

    private static void log(String event) {
        Log.i(TAG, event);
        PrintStream out = observer;
        if (out != null) out.println(event);
    }
    private static void require(boolean ok, String what) {
        if (!ok) throw new IllegalStateException(what);
    }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        if (!Build.DEVICE.startsWith("emu") && !Build.HARDWARE.startsWith("ranchu")) {
            finish();
            return;
        }
        // Only one driver may import the throwaway profiles and change the VPN.
        if (!started.compareAndSet(false, true)) {
            log("FAIL unexpected_activity_recreation");
            finish();
            return;
        }
        vpn = VpnRuntime.get(this);
        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        domain = new TextView(this);
        back = new Button(this);
        back.setText("Back");
        back.setOnClickListener(v -> {
            if (view != null && view.canGoBack()) view.goBack();
            else shutdown();
        });
        close = new Button(this);
        close.setText("Close");
        close.setOnClickListener(v -> shutdown());
        root.addView(domain);
        root.addView(back);
        root.addView(close);
        setContentView(root);
        new Thread(() -> {
            try {
                // The runner owns the other end of this app-private FIFO.
                observer = new PrintStream(new FileOutputStream(new File(getFilesDir(), "events")), true);
                experiment();
                log("DONE");
            } catch (Throwable e) {
                while (e.getCause() != null) e = e.getCause();
                // Never serialize platform exception messages, URLs, headers or configs.
                String reason = e.getMessage();
                log("FAIL " + phase + " " + e.getClass().getSimpleName() + " "
                        + (reason != null && reason.matches("[a-z_-]{1,40}") ? reason : "unknown"));
            } finally {
                if (observer != null) observer.close();
                runOnUiThread(this::shutdown);
                vpn.worker.execute(() -> { try { vpn.off(); } catch (Exception ignored) {} });
            }
        }, "lab-driver").start();
    }

    @Override public void onResume() { super.onResume(); foreground = true; }
    @Override public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        focused = hasFocus;
        if (!hasFocus && view != null) shutdown();
    }
    @Override public void onPause() {
        log("STATE pause " + phase);
        foreground = false;
        shutdown();
        super.onPause();
    }
    @Override public void onConfigurationChanged(Configuration configuration) {
        super.onConfigurationChanged(configuration);
        log("STATE config " + phase);
        shutdown();
        rotated = true;
    }

    private void shutdown() {
        if (proxy != null) proxy.block();
        if (view != null) {
            blockedAt = SystemClock.elapsedRealtime();
            WebView old = view;
            view = null;
            old.stopLoading();
            root.removeView(old);
            old.destroy();
            closedAt = SystemClock.elapsedRealtime();
            log("STATE destroyed " + phase);
        }
        domain.setText("");
        closed = true;
    }

    private static boolean allowed(Uri uri) {
        return "https".equals(uri.getScheme()) && ("v4.lab.test:8446".equals(uri.getEncodedAuthority())
                || "mix.lab.test:8446".equals(uri.getEncodedAuthority())
                || "v6.lab.test:8446".equals(uri.getEncodedAuthority()));
    }

    private void show(String path, boolean separate) {
        require(foreground && closed, "not_visible");
        title = "";
        visibleHost = "";
        closed = false;
        view = new WebView(this);
        if (separate) {
            WebViewCompat.setProfile(view, "lab-erovoice");
            profile = WebViewCompat.getProfile(view);
        }
        WebSettings settings = view.getSettings();
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setSupportMultipleWindows(true);
        settings.setJavaScriptCanOpenWindowsAutomatically(false);
        settings.setJavaScriptEnabled(false);
        settings.setDomStorageEnabled(false);
        view.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onCreateWindow(WebView source, boolean dialog, boolean gesture, Message result) {
                popup = true;
                return false;
            }
            @Override public void onReceivedTitle(WebView source, String value) {
                if (source == view) title = value;
            }
        });
        view.setDownloadListener((url, agent, disposition, type, length) -> download = true);
        view.setWebViewClient(new WebViewClient() {
            @Override public void onReceivedError(WebView source, WebResourceRequest req,
                    android.webkit.WebResourceError error) {
                if (source != view || !req.isForMainFrame()) return;
                String host = req.getUrl().getHost();
                if (host != null && proxy.noIPv4.contains(host)) {
                    source.post(() -> {
                        if (source != view) return;
                        shutdown();
                        domain.setText(NO_IPV4);
                        refusedRedirect = true;
                    });
                } else {
                    log("ERROR main=" + error.getErrorCode());
                }
            }

            @Override public boolean shouldOverrideUrlLoading(WebView source, WebResourceRequest req) {
                if (source != view) return true;
                Uri uri = req.getUrl();
                if ("lab-blocked".equals(uri.getScheme())) scheme = true;
                if ("http".equals(uri.getScheme())) cleartext = true;
                if (req.isRedirect() && !allowed(uri)) outside = true;
                return !allowed(uri);
            }
            private void display(WebView source, String url) {
                if (source != view) return;
                Uri uri = Uri.parse(url);
                if (!allowed(uri)) { shutdown(); return; }
                visibleHost = uri.getHost();
                domain.setText(visibleHost + " · JavaScript off — scripted pages cannot continue");
            }
            @Override public void onPageStarted(WebView source, String url, android.graphics.Bitmap icon) {
                display(source, url);
            }
            @Override public void doUpdateVisitedHistory(WebView source, String url, boolean reload) {
                display(source, url);
            }
        });
        root.addView(view, new LinearLayout.LayoutParams(-1, 0, 1));
        view.loadUrl(ORIGIN + "/" + path);
    }

    private <T> T ui(Callable<T> task) throws Exception {
        FutureTask<T> future = new FutureTask<>(task);
        runOnUiThread(future);
        return future.get(15, TimeUnit.SECONDS);
    }

    private <T> T worker(Callable<T> task) throws Exception {
        return vpn.worker.submit(task).get(35, TimeUnit.SECONDS);
    }

    private void await(BooleanSupplier ready, String reason) throws Exception {
        long deadline = SystemClock.elapsedRealtime() + 20000;
        while (!ready.getAsBoolean()) {
            require(SystemClock.elapsedRealtime() < deadline, reason);
            Thread.sleep(40);
        }
    }

    private void barrier(String name) throws Exception {
        log("WAIT " + name);
        File ack = new File(getFilesDir(), name);
        await(ack::exists, "observer_" + name);
    }

    private void connect(String id) throws Exception {
        require(closed, "active_view");
        worker(() -> {
            vpn.store.require(true);
            vpn.arm(id);
            return null;
        });
        require(!tryOpen("unverified", true, true) && proxy.blocked() && closed, "unverified");
        worker(() -> {
            vpn.connect();
            Map<String, Object> state = vpn.snapshot();
            require("connected".equals(state.get("state")), "vpn_" + state.get("reason"));
            require(id.equals(state.get("selected")), "profile");
            log("VPN verified " + state.get("country"));
            return null;
        });
    }

    private Network verified(boolean direct) throws Exception {
        return worker(() -> {
            ConnectivityManager cm = getSystemService(ConnectivityManager.class);
            Network bound = cm.getBoundNetworkForProcess();
            if (!direct || bound == null || !bound.equals(cm.getActiveNetwork())
                    || !"connected".equals(vpn.snapshot().get("state"))) return null;
            return bound;
        });
    }

    private void open(String path, boolean separate) throws Exception {
        phase = path;
        require(tryOpen(path, separate, true), "no_verified_network");
        await(() -> title.equals("ok-" + path), "page");
        require(TunnelProxy.HOST.equals(visibleHost), "domain");
    }

    private boolean tryOpen(String path, boolean separate, boolean direct) throws Exception {
        Network network = verified(direct);
        if (network == null || VpnService.prepare(this) != null) return false;
        ui(() -> {
            require(network.equals(getSystemService(ConnectivityManager.class).getBoundNetworkForProcess()), "stale");
            proxy.allow(network, !"grace".equals(path));
            show(path, separate);
            return null;
        });
        return true;
    }

    private void stopPage() throws Exception {
        ui(() -> close.performClick());
        require(closed, "close");
    }

    // The fixture places a single link or submit button across the viewport.
    // Send an actual touch sequence; no script injection, postUrl or direct redirect loads.
    private void tap() throws Exception {
        CountDownLatch drawn = new CountDownLatch(1);
        ui(() -> {
            view.postVisualStateCallback(1, new WebView.VisualStateCallback() {
                @Override public void onComplete(long id) { drawn.countDown(); }
            });
            return null;
        });
        require(drawn.await(10, TimeUnit.SECONDS), "not_drawn");
        ui(() -> {
            require(!view.getSettings().getJavaScriptEnabled() && !view.getSettings().getDomStorageEnabled(),
                    "script_or_storage");
            long down = SystemClock.uptimeMillis();
            for (int action : new int[]{MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP}) {
                MotionEvent event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action,
                        view.getWidth() / 2f, view.getHeight() / 2f, 0);
                event.setSource(android.view.InputDevice.SOURCE_TOUCHSCREEN);
                try { require(view.dispatchTouchEvent(event), "touch"); } finally { event.recycle(); }
            }
            return null;
        });
    }

    private void navigation() throws Exception {
        checkAAAA("mix.lab.test");
        checkAAAA("v6.lab.test");
        open("link", true);
        tap();
        await(() -> "ok-get".equals(title), "link");
        log("PASS touch_link");
        tap();
        await(() -> "ok-post".equals(title) && "mix.lab.test".equals(visibleHost), "get_redirect");
        log("PASS touch_get_mixed");
        tap();
        await(() -> "ok-finish".equals(title) && TunnelProxy.HOST.equals(visibleHost), "post_redirect");
        stopPage();
        log("PASS touch_link_get_302_mixed_post_307_v4");

        open("onlysix", true);
        tap();
        await(() -> refusedRedirect, "missing_no_ipv4_message");
        require(ui(() -> closed && foreground && focused && proxy.blocked()
                && NO_IPV4.contentEquals(domain.getText()) && proxy.noIPv4.contains("v6.lab.test")), "fallback");
        log("PASS ipv6_only_redirect_refused_before_upstream_socket");

        for (String page : new String[]{"popup", "scheme", "cleartext", "away", "download", "needsjs"}) {
            open(page, true);
            if ("needsjs".equals(page)) {
                tap();
                barrier("no_script_retry");
                require(ui(() -> !view.getSettings().getJavaScriptEnabled()
                        && "ok-needsjs".equals(title) && foreground && focused
                        && domain.getText().toString().contains("JavaScript off")), "script_fallback");
                ui(() -> back.performClick());
                require(closed, "back");
            } else {
                tap();
                switch (page) {
                    case "popup": await(() -> popup, "popup"); break;
                    case "scheme": await(() -> scheme, "scheme"); break;
                    case "cleartext": await(() -> cleartext, "cleartext"); break;
                    case "away": await(() -> outside, "outside"); break;
                    case "download": await(() -> download, "attachment"); break;
                }
                stopPage();
            }
            log("PASS refused_" + page);
        }
        open("denied", true);
        await(() -> proxy.denied.get() == 3, "excluded_subresources");
        stopPage();
        log("PASS excluded_subresources");
    }

    // Independent positive control: prove AAAA exists on the same VPN. The
    // browser's proxy never receives these answers or uses them to open sockets.
    private void checkAAAA(String host) throws Exception {
        Network network = verified(true);
        require(network != null, "dns_control_network");
        var answers = TunnelProxy.resolve(network, host, DnsResolver.TYPE_AAAA, new CancellationSignal());
        require(answers.size() == 1 && answers.get(0).equals(InetAddress.getByName("2001:db8:99::1")),
                "missing_aaaa");
    }

    private void experiment() throws Exception {
        await(() -> foreground && focused, "foreground");
        String version = ui(() -> WebView.getCurrentWebViewPackage().versionName);
        log("ENV api=" + Build.VERSION.SDK_INT + " webview=" + version);
        require((getApplicationInfo().flags & ApplicationInfo.FLAG_ALLOW_BACKUP) == 0, "backup");
        require(verified(true) == null, "off");
        String[] ids = worker(() -> {
            String[] result = new String[2];
            for (int i = 0; i < 2; i++) {
                File f = new File(getFilesDir(), (i + 2) + ".conf");
                String name = "Lab " + i;
                vpn.store.edit("import", null, name, new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8));
                Files.delete(f.toPath());
                Map<String, String> labels = (Map<String, String>) vpn.snapshot().get("profiles");
                result[i] = labels.entrySet().stream().filter(e -> name.equals(e.getValue()))
                        .findFirst().get().getKey();
            }
            return result;
        });

        phase = "calibration";
        ConnectivityManager cm = getSystemService(ConnectivityManager.class);
        await(() -> {
            NetworkCapabilities caps = cm.getNetworkCapabilities(cm.getActiveNetwork());
            return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR);
        }, "modem");
        Network plain = cm.getActiveNetwork();
        require("192.0.2.1".equals(plain.getByName("calibrate.lab.test").getHostAddress()),
                "direct_dns");
        barrier("calibration");
        phase = "features";
        for (String feature : new String[]{WebViewFeature.PROXY_OVERRIDE, WebViewFeature.MULTI_PROFILE,
                WebViewFeature.DELETE_BROWSING_DATA}) {
            boolean supported = ui(() -> WebViewFeature.isFeatureSupported(feature));
            log("FEATURE " + feature + " " + supported);
            require(supported, "unsupported");
        }
        proxy = new TunnelProxy();
        CountDownLatch ready = new CountDownLatch(1);
        ui(() -> {
            ProxyConfig rules = new ProxyConfig.Builder().addProxyRule(proxy.address())
                    .removeImplicitRules().build();
            ProxyController.getInstance().setProxyOverride(rules, getMainExecutor(), ready::countDown);
            vpn.listener = state -> {
                if (!"connected".equals(state.get("state"))) shutdown();
            };
            return null;
        });
        require(ready.await(10, TimeUnit.SECONDS), "proxy");
        require(!tryOpen("disabled", true, true) && proxy.blocked() && closed, "off");
        connect(ids[0]);
        require(!tryOpen("manual", true, false) && proxy.blocked() && closed, "proxy_mode");
        log("PASS off_unverified_and_non_direct_gate");
        phase = "isolation";
        open("other", false);
        android.webkit.WebStorage other = ui(() -> WebViewCompat.getProfile(view).getWebStorage());
        stopPage();
        open("seed", true);
        require(ui(() -> other != profile.getWebStorage()), "shared_storage");
        stopPage();
        open("verify", true);
        stopPage();
        open("othercheck", false);
        stopPage();
        CountDownLatch cleared = new CountDownLatch(1);
        ui(() -> {
            WebStorageCompat.deleteBrowsingData(profile.getWebStorage(), cleared::countDown);
            return null;
        });
        require(cleared.await(15, TimeUnit.SECONDS), "clear");
        open("cleared", true);
        stopPage();
        open("otheragain", false);
        stopPage();
        log("PASS distinct_storage_handles_clear_callback");
        navigation();
        transitions(ids);
        barrier("restore_matrix");
        for (String policy : new String[]{"one", "two", "three", "stage"}) {
            connect(ids[1]);
            for (String event : new String[]{"fast", "medium", "long", "drain", "over", "busy", "loss",
                    "revoke", "switch", "reconnect", "off"}) {
                trial(ids, policy, event);
            }
        }
    }

    private void openStream(String step) throws Exception {
        String only6 = "t6-" + step + "-0.lab.test";
        checkAAAA(only6);
        checkAAAA("t4-" + step + "-0.lab.test");
        open(step, true);
        await(() -> proxy.noIPv4.contains(only6), "missing_ipv6_denial");
        log("PASS no_ipv4_" + step);
    }

    // One monitored interval per fixture. The deadline runs outside the
    // single VPN worker and includes time spent waiting in its queue.
    private void trial(String[] ids, String policy, String event) throws Exception {
        String step = policy + event;
        boolean plan = event.equals("switch") || event.equals("reconnect") || event.equals("off");
        boolean revoke = event.equals("revoke");
        boolean loss = event.equals("loss");
        boolean busy = event.equals("busy");
        boolean staged = policy.equals("stage");
        int budget = policy.equals("one") ? 1000 : policy.equals("two") ? 2000 : 3000;
        openStream(step);
        barrier(step);
        Thread.sleep(1000);
        if (busy) {
            CountDownLatch occupied = new CountDownLatch(1);
            vpn.worker.execute(() -> {
                occupied.countDown();
                SystemClock.sleep(2400);
            });
            require(occupied.await(5, TimeUnit.SECONDS), "worker_not_busy");
        }
        long start = SystemClock.elapsedRealtime();
        require(VpnService.prepare(this) == null, "permission_before_probe");
        long[] nativeTimes = {-1, -1};
        Future<Boolean> probe = vpn.worker.submit(() -> {
            nativeTimes[0] = SystemClock.elapsedRealtime() - start;
            try {
                vpn.check();
                return "connected".equals(vpn.snapshot().get("state"));
            } finally {
                nativeTimes[1] = SystemClock.elapsedRealtime() - start;
            }
        });
        // The runner waits for the HTTPS request before triggering the change.
        if (plan || revoke) barrier("fire_" + step);
        boolean expired = false, soft = false, passed = false, permitted = true;
        // A successful, in-flight HTTPS check is not proof of continuing VPN
        // consent. Check on each elapsed second and again before releasing traffic.
        for (int limit = 1000; !plan && limit <= budget; limit += 1000) {
            try {
                passed = probe.get(start + limit - SystemClock.elapsedRealtime(), TimeUnit.MILLISECONDS);
                permitted = VpnService.prepare(this) == null;
                break;
            } catch (TimeoutException timeout) {
                expired = limit == budget;
                if (expired) break;
                permitted = VpnService.prepare(this) == null;
                if (!permitted) break;
                if (staged && !soft) {
                    proxy.pauseNew(true);
                    soft = true;
                }
            }
        }
        long decision = SystemClock.elapsedRealtime() - start;
        boolean survived = permitted && passed && !closed;
        if (survived) {
            require(!loss && !revoke && !plan, "unsafe_continuation");
            proxy.pauseNew(false);
            barrier("live_" + step);
            require(!closed, "unexpected_shutdown");
        }
        // Successful controls close manually only after a fresh image request.
        // On failure block immediately, without waiting for a worker callback.
        proxy.block();
        stopPage();
        require(proxy.blocked() && closed, "trial_gate");
        int held = proxy.pauseNew(false);
        if (soft && survived) require(held > 0, "missing_held_connect");
        // Only the over-budget healthy control attempts to interrupt active
        // native I/O. A cancelled Future is not evidence that check() stopped.
        boolean cancel = (busy || event.equals("over")) && expired && probe.cancel(!busy);
        if (expired) permitted = VpnService.prepare(this) == null;
        barrier("sealed_" + step);
        boolean healthy = verified(true) != null; // FIFO fence behind check(), including after cancel
        long drained = SystemClock.elapsedRealtime() - start;
        require((busy && cancel) ? nativeTimes[0] < 0 : nativeTimes[1] >= 0, "native_fence");
        require(permitted != revoke, "permission");
        if (loss || revoke) require(!healthy && !survived, "unexpected_route");
        else if (!event.equals("over")) require(healthy, "unhealthy_control");
        long change = -1;
        if (plan) {
            change = SystemClock.elapsedRealtime() - start;
            require(closedAt <= start + change && proxy.blocked(), "trial_order");
            if (event.equals("off")) {
                worker(() -> { vpn.off(); return null; });
                require(verified(true) == null, "trial_off");
            } else connect(ids[0]);
        }
        log("STATE trial " + step + " decision_ms=" + decision + " closed_ms=" + (closedAt - start)
                + " https_ok=" + passed + " permitted=" + permitted
                + " change_ms=" + change + " expired=" + expired + " held=" + held
                + " survived=" + survived + " false_positive=" + (!plan && !loss && !revoke && !survived)
                + " cancel=" + cancel + " native_start_ms=" + nativeTimes[0] + " native_end_ms=" + nativeTimes[1]
                + " fence_ms=" + drained + " healthy=" + healthy);
        barrier("end_" + step);
        if (revoke) barrier("restore_" + step);
        if (!plan && !healthy) connect(ids[1]);
    }

    // Lab comparison: an independent deadline must not queue behind the 8s
    // native check. Only the synthetic peer is probed at this frequency.
    private void watchPeer() {
        try {
            while (!closed) {
                Thread.sleep(1000);
                if (closed) return;
                long start = SystemClock.elapsedRealtime();
                vpn.worker.submit(vpn::check).get(1, TimeUnit.SECONDS);
                log("STATE probe_ok elapsed_ms=" + (SystemClock.elapsedRealtime() - start));
            }
        } catch (TimeoutException timeout) {
            deadlineExpired = true;
            proxy.block();
            log("STATE watchdog_deadline");
            runOnUiThread(this::shutdown);
        } catch (Exception e) {
            proxy.block();
            runOnUiThread(this::shutdown);
            log("FAIL watchdog");
        }
    }

    private void transitions(String[] ids) throws Exception {
        for (String step : new String[]{"close", "rotation", "background", "switch", "reconnect", "slow", "loss", "watch", "off", "revoke", "grace"}) {
            if ("grace".equals(step)) {
                barrier("restore_permission");
                connect(ids[1]);
                log("STATE repeat_revoke_without_forced_reset");
            }
            openStream(step);
            Thread watcher = null;
            deadlineExpired = false;
            if ("watch".equals(step)) {
                worker(() -> { vpn.check(); return null; });
                require(verified(true) != null, "healthy_probe");
                watcher = new Thread(this::watchPeer, "lab-deadline");
                watcher.start();
            }
            barrier(step);
            long start = SystemClock.elapsedRealtime();
            long change = -1;
            switch (step) {
                case "rotation":
                    rotated = false;
                    ui(() -> {
                        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE);
                        return null;
                    });
                    await(() -> rotated && closed && foreground, "rotation");
                    break;
                case "background":
                    await(() -> closed && !foreground, "background");
                    break;
                case "loss":
                    // The observer has taken the peer down while the page was active.
                    worker(() -> { vpn.check(); return null; });
                    require(verified(true) == null, "failed_probe");
                    await(() -> closed, "loss_callback");
                    break;
                case "watch":
                    await(() -> closed, "watchdog");
                    break;
                case "slow":
                    watcher = new Thread(this::watchPeer, "lab-slow-control");
                    watcher.start();
                    await(() -> closed, "slow_control");
                    break;
                case "revoke":
                case "grace":
                    require(VpnService.prepare(this) != null, "permission");
                    await(() -> closed, "revocation");
                    require(verified(true) == null, "revoked");
                    break;
                default:
                    stopPage();
                    if (!"close".equals(step)) {
                        require(proxy.blocked(), "gate_before_change");
                        barrier("sealed_" + step);
                        change = SystemClock.elapsedRealtime();
                    }
                    if ("off".equals(step)) {
                        worker(() -> { vpn.off(); return null; });
                        require(verified(true) == null, "off");
                    } else if ("switch".equals(step) || "reconnect".equals(step)) {
                        connect(ids[1]);
                    }
            }
            require(proxy.blocked() && closed, "active_after_transition");
            require(change < 0 || closedAt <= change, "late_shutdown");
            if (change < 0) barrier("sealed_" + step);
            if (watcher != null) {
                watcher.join(3000);
                require(!watcher.isAlive() && deadlineExpired, "watchdog_stale");
                boolean healthy = verified(true) != null;
                require(healthy == "slow".equals(step), "unexpected_vpn_result");
                log("STATE watchdog_" + step + " false_positive=" + healthy);
            }
            if ("background".equals(step)) {
                barrier("resume");
                await(() -> foreground && focused && closed, "resume");
            }
            log("STATE " + step + " gate_ms=" + (blockedAt - start) + " closed_ms=" + (closedAt - start)
                    + " change_ms=" + (change < 0 ? -1 : change - start));
            barrier("end_" + step);
            if ("off".equals(step) || "loss".equals(step) || "watch".equals(step)) connect(ids[1]);
            log("PASS local_shutdown_" + step);
        }
    }
}
