package com.meteor.kikoeruflutter;

import android.app.Activity;
import android.content.pm.ActivityInfo;
import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.Uri;
import android.net.VpnService;
import android.os.Build;
import android.os.Bundle;
import android.os.Message;
import android.os.SystemClock;
import android.util.Log;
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
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Standalone emulator probe. No intents, inputs or URLs from the product. */
public final class Lab extends Activity {
    private static final String TAG = "HiraukanLab";
    private static final AtomicBoolean started = new AtomicBoolean();
    private static final String ORIGIN = TunnelProxy.ORIGIN;
    private TextView domain;
    private Button back, close;
    private LinearLayout root;
    private VpnRuntime vpn;
    private TunnelProxy proxy;
    private volatile boolean foreground, focused, rotated, closed = true;
    private volatile String title = "", phase = "startup";
    private volatile boolean popup, download, scheme;
    private WebView view;
    private Profile profile;

    private static void log(String event) { Log.i(TAG, event); }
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
                experiment();
                log("DONE");
            } catch (Throwable e) {
                while (e.getCause() != null) e = e.getCause();
                // Never serialize platform exception messages, URLs, headers or configs.
                String reason = e.getMessage();
                log("FAIL " + phase + " " + e.getClass().getSimpleName() + " "
                        + (reason != null && reason.matches("[a-z_-]{1,40}") ? reason : "unknown"));
            } finally {
                runOnUiThread(this::shutdown);
                vpn.worker.execute(() -> { try { vpn.off(); } catch (Exception ignored) {} });
            }
        }, "lab-driver").start();
    }

    @Override public void onResume() { super.onResume(); foreground = true; }
    @Override public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        focused = hasFocus;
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
            WebView old = view;
            view = null;
            old.stopLoading();
            root.removeView(old);
            old.destroy();
        }
        domain.setText("");
        closed = true;
    }

    private static boolean allowed(Uri uri, String authority) {
        return "https".equals(uri.getScheme()) && authority.equals(uri.getEncodedAuthority());
    }

    private void show(String path, boolean separate) {
        require(foreground && closed, "not_visible");
        boolean scriptless = path.startsWith("static_");
        String authority = TunnelProxy.HOST + ("control".equals(path) ? ":8444" : scriptless ? ":8446" : ":8443");
        title = "";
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
        // Exercise the refusal callback even for a script-generated popup.
        settings.setJavaScriptCanOpenWindowsAutomatically(true);
        settings.setJavaScriptEnabled(!scriptless);
        settings.setDomStorageEnabled(true);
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
                if (source == view && req.isForMainFrame()) log("ERROR main=" + error.getErrorCode());
            }

            @Override public boolean shouldOverrideUrlLoading(WebView source, WebResourceRequest req) {
                if (!"https".equals(req.getUrl().getScheme())) scheme = true;
                return source != view || !allowed(req.getUrl(), authority);
            }
            @Override public void onPageStarted(WebView source, String url, android.graphics.Bitmap icon) {
                if (source != view) return;
                if ("control".equals(phase)) log("STATE control_started");
                Uri uri = Uri.parse(url);
                if (!allowed(uri, authority)) { shutdown(); return; }
                domain.setText(uri.getHost());
            }
        });
        root.addView(view, new LinearLayout.LayoutParams(-1, 0, 1));
        view.loadUrl("https://" + authority + "/" + path);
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
        await(ack::exists, "observer");
    }

    private void connect(String id) throws Exception {
        require(closed, "active_view");
        worker(() -> {
            vpn.store.require(true);
            vpn.arm(id);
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
        Network network = verified(true);
        require(network != null, "no_verified_network");
        ui(() -> {
            require(network.equals(getSystemService(ConnectivityManager.class).getBoundNetworkForProcess()), "stale");
            proxy.allow(network, path.startsWith("static_"));
            show(path, separate);
            return null;
        });
        await(() -> title.equals("ok-" + path), "page");
        require(ui(() -> TunnelProxy.HOST.contentEquals(domain.getText())), "domain");
    }

    private void stopPage() throws Exception {
        ui(() -> close.performClick());
        require(closed, "close");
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

        phase = "control";
        connect(ids[0]);
        // Deliberately leave a synthetic page open through unbinding, once.
        await(() -> foreground && focused, "control_focus");
        ui(() -> { show("control", false); return null; });
        await(() -> title.equals("ok-control") || closed, "control_load");
        require(!closed, "early_close");
        barrier("control");
        worker(() -> { vpn.off(); return null; });
        barrier("unbound");
        stopPage();
        barrier("guarded");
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
        require(verified(true) == null, "off");
        connect(ids[0]);
        require(verified(false) == null, "proxy_mode");
        log("PASS off_and_non_direct_gate");
        phase = "isolation";
        open("other", false);
        stopPage();
        open("seed", true);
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
        log("PASS isolated_cookie_storage_clear");

        phase = "navigation";
        open("navigation", true);
        log("NAV popup=" + popup + " attachment=" + download + " scheme=" + scheme + " denied=" + proxy.denied.get());
        await(() -> popup && download && scheme && proxy.denied.get() > 0, "callbacks");
        ui(() -> { view.loadUrl(ORIGIN + "/second"); return null; });
        await(() -> title.equals("ok-second"), "second");
        ui(() -> back.performClick());
        await(() -> title.equals("ok-navigation"), "back");
        stopPage();
        log("PASS domain_back_popup_scheme_attachment_external_block");

        transitions(ids, "");
        barrier("restore_permission");
        connect(ids[0]);
        transitions(ids, "static_");
    }

    private void transitions(String[] ids, String prefix) throws Exception {
        for (String step : new String[]{"close", "rotation", "background", "switch", "reconnect", "loss", "off", "revoke"}) {
            String test = prefix + step;
            open(test, true);
            barrier(test);
            switch (step) {
                case "rotation":
                    rotated = false;
                    ui(() -> {
                        setRequestedOrientation(prefix.isEmpty() ? ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                                : ActivityInfo.SCREEN_ORIENTATION_PORTRAIT);
                        return null;
                    });
                    await(() -> rotated && closed && foreground, "rotation");
                    break;
                case "background":
                    await(() -> closed && !foreground, "background");
                    barrier(prefix + "resume");
                    await(() -> foreground && focused, "resume");
                    break;
                case "loss":
                    // The observer has taken the peer down while the page was active.
                    worker(() -> { vpn.check(); return null; });
                    require(verified(true) == null, "failed_probe");
                    await(() -> closed, "loss_callback");
                    break;
                case "revoke":
                    require(VpnService.prepare(this) != null, "permission");
                    await(() -> closed, "revocation");
                    require(verified(true) == null, "revoked");
                    break;
                default:
                    stopPage();
                    if ("switch".equals(step)) barrier(prefix + "before_switch");
                    if ("off".equals(step)) {
                        worker(() -> { vpn.off(); return null; });
                        require(verified(true) == null, "off");
                    } else if ("switch".equals(step) || "reconnect".equals(step)) {
                        connect(ids[1]);
                    }
            }
            require(proxy.blocked() && closed, "active_after_transition");
            barrier("end_" + test);
            if ("off".equals(step) || "loss".equals(step)) connect(ids[1]);
            log("PASS local_shutdown_" + test);
        }
    }
}
