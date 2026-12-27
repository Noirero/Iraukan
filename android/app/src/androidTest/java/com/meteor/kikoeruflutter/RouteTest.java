package com.meteor.kikoeruflutter;

import static org.junit.Assert.*;

import android.app.Instrumentation;
import android.app.Notification;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.Uri;
import android.net.VpnService;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.service.notification.StatusBarNotification;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import androidx.test.platform.app.InstrumentationRegistry;
import androidx.webkit.ProxyController;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.plugin.common.MethodChannel;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.Test;

/** Disposable emulator only. No WireGuard keys, forwarding or public requests. */
public final class RouteTest {
    private final Instrumentation runner = InstrumentationRegistry.getInstrumentation();
    private final Context app = runner.getTargetContext();
    private final ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
    private FlutterEngine engine;
    private MethodChannel probe;
    private DownloadPage page;
    private WebView tab;

    private void allowFixture(String pkg) throws Exception {
        try (ParcelFileDescriptor.AutoCloseInputStream input = new ParcelFileDescriptor.AutoCloseInputStream(
                runner.getUiAutomation().executeShellCommand("appops set " + pkg + " ACTIVATE_VPN allow"))) {
            assertEquals("", new String(input.readAllBytes()).trim());
        }
    }

    private Network vpn(String address) throws Exception {
        long end = SystemClock.elapsedRealtime() + 10000;
        do {
            Network current = cm.getActiveNetwork();
            if (current != null && cm.getLinkProperties(current) != null &&
                    cm.getLinkProperties(current).getLinkAddresses().stream().anyMatch(
                            a -> address.equals(a.getAddress().getHostAddress()))) return current;
            SystemClock.sleep(50);
        } while (SystemClock.elapsedRealtime() < end);
        throw new AssertionError("VPN did not become the app default: " + address);
    }

    private Notification notification(String action) {
        NotificationManager manager = app.getSystemService(NotificationManager.class);
        long end = SystemClock.elapsedRealtime() + 5000;
        do {
            Notification vpn = null;
            for (StatusBarNotification item : manager.getActiveNotifications()) {
                if (item.getId() == 8642) vpn = item.getNotification();
            }
            if (action == null && vpn == null) return null;
            if (action != null && vpn != null && vpn.actions != null && vpn.actions.length == 1
                    && action.contentEquals(vpn.actions[0].title)) return vpn;
            SystemClock.sleep(50);
        } while (SystemClock.elapsedRealtime() < end);
        throw new AssertionError("Expected VPN notification action: " + action);
    }

    @Test public void notificationTurnsOffWithoutAnActivityOrFlutterEngine() throws Exception {
        assertEquals("routes", InstrumentationRegistry.getArguments().getString("disposable"));
        assertEquals("ranchu", Build.HARDWARE);
        assertEquals(RouteFixture.TARGET, app.getPackageName());
        allowFixture(app.getPackageName());
        assertNull(VpnService.prepare(app));
        runner.getUiAutomation().grantRuntimePermission(app.getPackageName(), "android.permission.POST_NOTIFICATIONS");
        VpnRuntime runtime = VpnRuntime.get(app);
        assertFalse(runtime.store.required());
        CompletableFuture<Void> off = new CompletableFuture<>();
        runner.runOnMainSync(() -> runtime.listener = state -> {
            if ("off".equals(state.get("state")) && Boolean.TRUE.equals(state.get("notificationOff")))
                off.complete(null);
        });
        try {
            runtime.store.require(true);
            runtime.startService();
            IraukanVpnService service = IraukanVpnService.current();
            service.verified(); // Simulate proof; this test does not connect to a peer.
            Notification id = notification("Matikan VPN");
            assertEquals("VPN Iraukan · WireGuard", id.extras.getString(Notification.EXTRA_TITLE));
            assertTrue(id.contentIntent.isActivity() && id.contentIntent.isImmutable());
            runner.runOnMainSync(() -> IraukanVpnService.setLanguage("en"));
            Notification en = notification("Turn off VPN");
            assertEquals("Connected", en.extras.getString(Notification.EXTRA_TEXT));
            PendingIntent stop = en.actions[0].actionIntent;
            assertTrue(stop.isBroadcast() && stop.isImmutable());
            stop.send();
            off.get(10, TimeUnit.SECONDS);
            assertNull(IraukanVpnService.current());
            assertFalse(runtime.store.required());
            assertNull(cm.getBoundNetworkForProcess());
            assertNull(notification(null));
            try {
                stop.send();
                fail("The old action should expire with its service");
            } catch (PendingIntent.CanceledException expected) { /* stale tap */ }
        } finally {
            runner.runOnMainSync(() -> {
                runtime.listener = null;
                IraukanVpnService.setLanguage("id");
            });
            runtime.off();
        }
    }

    private static void expectSyn(ParcelFileDescriptor tun, int... destinations) throws Exception {
        Set<Integer> missing = new HashSet<>();
        for (int destination : destinations) missing.add(destination);
        StructPollfd fd = new StructPollfd();
        fd.fd = tun.getFileDescriptor();
        fd.events = (short) OsConstants.POLLIN;
        byte[] packet = new byte[4096];
        long end = SystemClock.elapsedRealtime() + 15000;
        while (!missing.isEmpty() && SystemClock.elapsedRealtime() < end) {
            if (Os.poll(new StructPollfd[]{fd}, 500) <= 0) continue;
            int len = Os.read(fd.fd, packet, 0, packet.length);
            int tcp = (packet[0] & 15) * 4;
            if (len >= tcp + 20 && (packet[0] >> 4) == 4 && packet[9] == 6 &&
                    packet[16] == (byte) 192 && packet[17] == 0 && packet[18] == 2 &&
                    packet[tcp + 2] == 1 && packet[tcp + 3] == (byte) 187 && (packet[tcp + 13] & 2) != 0)
                missing.remove((int) packet[19]);
        }
        assertTrue("Missing TCP SYN on TUN for test destinations " + missing, missing.isEmpty());
    }

    @Test public void catalogUsesAppTunWhileBrowserAndFileFollowTheOutsideNetworkThenOtherVpn() throws Exception {
        assertEquals("routes", InstrumentationRegistry.getArguments().getString("disposable"));
        assertEquals("ranchu", Build.HARDWARE);
        assertEquals(RouteFixture.TARGET, app.getPackageName());
        assertEquals(RouteFixture.TARGET + ".test", runner.getContext().getPackageName());
        Network physical = cm.getActiveNetwork();
        assertTrue(cm.getNetworkCapabilities(physical).hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN));
        VpnRuntime runtime = VpnRuntime.get(app);
        assertFalse(runtime.store.required());
        allowFixture(app.getPackageName());
        allowFixture(runner.getContext().getPackageName());
        assertNull(VpnService.prepare(app));
        CompletableFuture<Void> ready = new CompletableFuture<>(), off = new CompletableFuture<>();
        runner.runOnMainSync(() -> {
            engine = new FlutterEngine(app, null, false);
            probe = new MethodChannel(engine.getDartExecutor(), "test/routes");
            probe.setMethodCallHandler((call, result) -> {
                if (call.method.equals("ready")) ready.complete(null);
                result.success(null);
            });
            engine.getDartExecutor().executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault());
            runtime.listener = state -> {
                if ("off".equals(state.get("state")) && Boolean.TRUE.equals(state.get("revoked"))) off.complete(null);
            };
        });
        try {
            ready.get(30, TimeUnit.SECONDS);
            runtime.store.require(true);
            runtime.startService();
            IraukanVpnService service = IraukanVpnService.current();
            try (ParcelFileDescriptor internal = RouteFixture.tunnel(service.getBuilder(), "192.0.2.1")) {
                assertNotNull(internal);
                Network bound = vpn("192.0.2.1");
                assertTrue(cm.bindProcessToNetwork(bound));
                runner.runOnMainSync(() -> probe.invokeMethod("catalog", null));
                expectSyn(internal, 11, 12, 15, 16);
                Set<String> reached = java.util.concurrent.ConcurrentHashMap.newKeySet();
                CompletableFuture<Void> both = new CompletableFuture<>();
                // Substitute only the DNS destination and port: the special AVD
                // gateway reaches the runner's loopback, never a public site.
                try (DownloadNetwork listener = new DownloadNetwork(service, cm) {
                    @Override Socket dial(String host) throws IOException {
                        if (!host.equals("browser.test") && !host.equals("download.test")) throw new IOException();
                        Socket result = connectOutside(physical, new InetSocketAddress("10.0.2.2", 18058));
                        reached.add(host);
                        if (reached.size() == 2) both.complete(null);
                        return result;
                    }
                }) {
                    runner.runOnMainSync(() -> {
                        page = new DownloadPage(app, new MethodChannel(DownloadPageTest.MESSENGER, "browser"));
                        tab = page.createTab();
                        new MethodChannel(engine.getDartExecutor(), "hiraukan/download-tools")
                                .setMethodCallHandler((call, result) -> result.success(listener.localPort()));
                        ProxyController.getInstance().setProxyOverride(DownloadPage.proxy(listener.localPort()),
                                app.getMainExecutor(), () -> tab.loadUrl("https://browser.test/"));
                        probe.invokeMethod("outside", null);
                    });
                    try {
                        both.get(30, TimeUnit.SECONDS);
                    } catch (java.util.concurrent.TimeoutException e) {
                        throw new AssertionError("Protected connections reached: " + reached, e);
                    }
                    // dial() finishes before CONNECT replies and forwards either ClientHello.
                    try (Socket receipt = listener.connectOutside(physical, new InetSocketAddress("10.0.2.2", 18059))) {
                        receipt.setSoTimeout(15000);
                        assertEquals("Missing TLS receipt from route sink", 'Y', receipt.getInputStream().read());
                    }
                    assertEquals(bound, cm.getBoundNetworkForProcess());
                    assertEquals(bound, cm.getActiveNetwork());
                    try (ParcelFileDescriptor other = app.getContentResolver().openFileDescriptor(
                            Uri.parse("content://com.noirero.hiraukan.beta.test.routes/tun"), "r")) {
                        assertNotNull(other);
                        off.get(15, TimeUnit.SECONDS);
                        assertFalse(runtime.store.required());
                        assertNull(cm.getBoundNetworkForProcess());
                        assertNotEquals(bound, vpn("192.0.2.2"));
                        assertEquals(0, DownloadNetwork.port(app));
                        runner.runOnMainSync(() -> {
                            DownloadTools.register(app, engine.getDartExecutor());
                            // Numeric fixture only; no page is ever served.
                            tab.setWebViewClient(new WebViewClient());
                            ProxyController.getInstance().clearProxyOverride(app.getMainExecutor(), () ->
                                    tab.loadUrl("https://192.0.2.13/"));
                            probe.invokeMethod("external", null);
                        });
                        expectSyn(other, 13, 14);
                    }
                }
            }
        } finally {
            runner.runOnMainSync(() -> {
                runtime.listener = null;
                if (page != null) page.dispose();
                engine.destroy();
            });
            runtime.off();
        }
    }

    @Test public void remuxAndDecodeLocalAudioAndRefuseWrongDuration() throws Exception {
        assertEquals("routes", InstrumentationRegistry.getArguments().getString("disposable"));
        assertEquals("ranchu", Build.HARDWARE);
        CompletableFuture<Boolean> validated = new CompletableFuture<>();
        runner.runOnMainSync(() -> {
            engine = new FlutterEngine(app, null, false);
            engine.getPlugins().add(new com.antonkarpenko.ffmpegkit.FFmpegKitFlutterPlugin());
            probe = new MethodChannel(engine.getDartExecutor(), "test/routes");
            probe.setMethodCallHandler((call, result) -> {
                result.success(null);
                if (!"ready".equals(call.method)) return;
                probe.invokeMethod("package", null, new MethodChannel.Result() {
                    @Override public void success(Object value) { validated.complete(Boolean.TRUE.equals(value)); }
                    @Override public void error(String code, String message, Object details) {
                        validated.completeExceptionally(new AssertionError(code + ": " + message));
                    }
                    @Override public void notImplemented() { validated.complete(false); }
                });
            });
            engine.getDartExecutor().executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault());
        });
        try {
            assertTrue(validated.get(60, TimeUnit.SECONDS));
        } finally {
            runner.runOnMainSync(() -> engine.destroy());
        }
    }
}
