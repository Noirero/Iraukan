package com.meteor.kikoeruflutter;

import static org.junit.Assert.*;

import android.app.Instrumentation;
import android.webkit.CookieManager;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.webkit.WebViewCompat;
import androidx.webkit.ProxyController;
import java.io.BufferedReader;
import java.io.ByteArrayInputStream;
import java.io.InputStreamReader;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.Test;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public class DownloadPageTest {
    static final BinaryMessenger MESSENGER = new BinaryMessenger() {
        public void send(String name, ByteBuffer data) {}
        public void send(String name, ByteBuffer data, BinaryReply reply) {}
        public void setMessageHandler(String name, BinaryMessageHandler handler) {}
    };

    @Test public void isolatedWebViewConnectsToConfiguredLocalProxy() throws Exception {
        Instrumentation runner = InstrumentationRegistry.getInstrumentation();
        CompletableFuture<Void> cleared = new CompletableFuture<>();
        DownloadPage[] pages = new DownloadPage[1];
        try (ServerSocket server = new ServerSocket(0, 2, InetAddress.getByName("127.0.0.1"))) {
            server.setSoTimeout(15000);
            int port = server.getLocalPort();
            runner.runOnMainSync(() -> {
                DownloadPage page = new DownloadPage(runner.getTargetContext(), new MethodChannel(MESSENGER, "route"));
                pages[0] = page;
                WebView tab = page.createTab();
                ProxyController.getInstance().setProxyOverride(DownloadPage.proxy(port), tab.getContext().getMainExecutor(),
                        () -> tab.loadUrl("https://download.test/fixture"));
            });
            try (Socket socket = server.accept()) {
                socket.setSoTimeout(5000);
                String line = new BufferedReader(new InputStreamReader(socket.getInputStream())).readLine();
                assertEquals("download.test", DownloadNetwork.target(line));
            }
        } finally {
            runner.runOnMainSync(() -> {
                if (pages[0] != null) pages[0].dispose();
                ProxyController.getInstance().clearProxyOverride(runner.getTargetContext().getMainExecutor(),
                        () -> cleared.complete(null));
            });
            cleared.get(15, TimeUnit.SECONDS);
        }
    }

    @Test public void publicDownloadsDoNotSelectTheInternalTunnel() throws Exception {
        assertTrue(DownloadNetwork.physical(false, true, true, true));
        assertFalse(DownloadNetwork.physical(true, true, true, true));
        assertFalse(DownloadNetwork.physical(false, false, true, true));
        assertFalse(DownloadNetwork.physical(false, true, true, false));
        assertEquals(0, DownloadNetwork.port(InstrumentationRegistry.getInstrumentation().getTargetContext()));
        assertEquals("pixeldrain.com", DownloadNetwork.target("CONNECT pixeldrain.com:443 HTTP/1.1"));
        for (String target : new String[]{"127.0.0.1:443", "asmr.one:443", "host.test:22", "a@host.test:443"})
            assertNull(DownloadNetwork.target("CONNECT " + target + " HTTP/1.1"));
    }

    @Test public void filenameSurvivesGenericMimeAndEncodedDisposition() {
        String api = "https://pixeldrain.com/api/file/example?download";
        String page = "https://pixeldrain.com/u/example";
        String title = "RJ01746673.rar ~ pixeldrain";
        assertEquals("RJ01746673.rar", DownloadName.suggest(page, title, api, "attachment",
                "application/octet-stream", "example.bin"));
        assertEquals("example.bin", DownloadName.suggest("https://other.test/", title, api, null,
                "application/octet-stream", "example.bin"));
        assertEquals("bad.apk", DownloadName.suggest(page, title, api, "attachment; filename=bad.apk",
                "application/octet-stream", "example.bin"));
        assertEquals("RJ01746673 _ Extra.rar", DownloadName.resolve(
                "attachment; filename=\"fallback.bin\"; filename*=UTF-8''RJ01746673%20%26%20Extra.rar",
                "application/octet-stream", "download.bin"));
        assertEquals("Album.rar", DownloadName.resolve("attachment; filename=\"Album.rar\"",
                "application/octet-stream", "Album.bin"));
        assertEquals("track.rar", DownloadName.resolve(null, "application/vnd.rar", "track.bin"));
        assertEquals("", DownloadName.resolve("attachment; filename=\"../x.rar\"", null, "x.rar"));
    }

    @Test public void rejectsAmbiguousAndLocalNavigations() {
        assertTrue(DownloadOrigin.start("https://ouo.io/fixture"));
        assertTrue(DownloadOrigin.start("https://ouo.press/a?b=1"));
        assertFalse(DownloadOrigin.start("https://ouo.io.example.org/x"));
        assertEquals("host.test", DownloadOrigin.host("https://host.test/file"));
        for (String bad : new String[] {"file:///x", "javascript:alert(1)", "content://provider/x",
                "http://host.test/", "intent://host.test/", "https://host.test@evil.test/x",
                "https://host.test\\@evil.test/", "https://127.0.0.1/x", "https://[::1]/",
                "https://api.asmr.one/", "https://api.asmr-200.com/", "https://localhost/", "https://host.test:1234/"}) {
            assertNull(bad, DownloadOrigin.host(bad));
        }
    }

    @Test public void siteAdFilterSkipsOnlyReviewedSubresourcesAndCanBeTurnedOff() throws Exception {
        Instrumentation runner = InstrumentationRegistry.getInstrumentation();
        DownloadPage[] page = new DownloadPage[1];
        WebView[] tab = new WebView[1];
        String ads = "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js";
        String file = "https://files.test/album.zip";
        String first = "https://ouo.press/fixture";
        String second = "https://ouo.io/fixture";
        try {
            runner.runOnMainSync(() -> {
                page[0] = new DownloadPage(runner.getTargetContext(), new MethodChannel(MESSENGER, "ads"));
                tab[0] = page[0].createTab();
                WebViewClient browser = tab[0].getWebViewClient();
                tab[0].setWebViewClient(new WebViewClient() {
                    @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                        WebResourceResponse filtered = browser.shouldInterceptRequest(view, request);
                        if (filtered != null) return filtered;
                        String url = request.getUrl().toString();
                        if (url.startsWith(ads + "?")) return response("application/javascript", "window.adRan=true;");
                        if (url.equals(file)) return response("text/html", "<title>Fixture file</title>");
                        if (url.startsWith(first + "?") || url.startsWith(second + "?")) {
                            String policy = url.endsWith("no-referrer") ? " referrerpolicy='no-referrer'" : "";
                            return response("text/html", "<!doctype html><title>Fixture page</title>"
                                    + "<script src='" + ads + "?" + request.getUrl().getQuery() + "'" + policy + "></script>"
                                    + "<a id='download' href='" + file + "'>Download</a>");
                        }
                        return new WebResourceResponse("text/plain", "UTF-8", 404, "Not Found", null, null);
                    }
                });
            });
            visit(runner, tab[0], first + "?visit=1", "\"Fixture page:true\"");
            assertTrue(filter(runner, page[0], "ouo.press", true));
            visit(runner, tab[0], first + "?visit=2", "\"Fixture page:false\"");
            visit(runner, tab[0], first + "?visit=no-referrer", "\"Fixture page:true\"");
            assertFalse(filter(runner, page[0], "ouo.io", false));
            visit(runner, tab[0], second + "?visit=3", "\"Fixture page:true\"");
            visit(runner, tab[0], first + "?visit=4", "\"Fixture page:false\"");
            runner.runOnMainSync(() -> tab[0].evaluateJavascript("document.getElementById('download').click()", null));
            waitForState(runner, tab[0], file, "\"Fixture file:false\"");
            visit(runner, tab[0], first + "?visit=5", "\"Fixture page:false\"");
            assertTrue(filter(runner, page[0], "ouo.press", false));
            visit(runner, tab[0], first + "?visit=6", "\"Fixture page:true\"");
        } finally {
            runner.runOnMainSync(() -> {
                if (page[0] != null) page[0].dispose();
            });
        }
    }

    @Test public void adRulesMatchExactThirdPartyScriptEndpoints() {
        DownloadAdFilter filter = new DownloadAdFilter();
        String site = "ouo.press";
        String ad = "pagead2.googlesyndication.com";
        String tag = "/tag/js/gpt.js";
        Map<String, String> fromSite = Map.of("referer", "https://ouo.press/");
        filter.pageChanged(site);
        assertFalse(filter.blocks(ad, "https://" + ad + tag, fromSite));
        filter.setEnabled(site, true);
        assertTrue(filter.blocks(ad, "https://" + ad + tag, fromSite));
        assertTrue(filter.blocks("securepubads.g.doubleclick.net", "https://securepubads.g.doubleclick.net" + tag, fromSite));
        assertFalse(filter.blocks(ad, "https://" + ad + tag, Map.of()));
        assertFalse(filter.blocks(ad, "https://" + ad + tag, Map.of("Referer", "https://ouo.io/")));
        assertFalse(filter.blocks(ad, "https://" + ad + "/album.zip?path=" + tag, fromSite));
        assertFalse(filter.blocks(ad, "https://" + ad + tag + ".zip", fromSite));
        assertFalse(filter.blocks(ad + ".files.test", "https://" + ad + ".files.test" + tag, fromSite));
        filter.pageChanged(ad);
        filter.setEnabled(ad, true);
        assertFalse(filter.blocks(ad, "https://" + ad + tag, Map.of("Referer", "https://" + ad + "/")));
        filter.clear();
        filter.pageChanged(site);
        assertFalse(filter.blocks(ad, "https://" + ad + tag, fromSite));
    }

    private static WebResourceResponse response(String type, String body) {
        return new WebResourceResponse(type, "UTF-8", 200, "OK", Map.of("Cache-Control", "no-store"),
                new ByteArrayInputStream(body.getBytes(StandardCharsets.UTF_8)));
    }

    private static boolean filter(Instrumentation runner, DownloadPage page, String host, boolean enabled)
            throws Exception {
        CompletableFuture<Boolean> applied = new CompletableFuture<>();
        runner.runOnMainSync(() -> page.onMethodCall(new MethodCall("adFilter", Map.of("host", host, "enabled", enabled)),
                new MethodChannel.Result() {
                    public void success(Object result) { applied.complete(Boolean.TRUE.equals(result)); }
                    public void error(String code, String message, Object details) { applied.complete(false); }
                    public void notImplemented() { applied.complete(false); }
                }));
        return applied.get(5, TimeUnit.SECONDS);
    }

    private static void visit(Instrumentation runner, WebView tab, String url, String expected) throws Exception {
        runner.runOnMainSync(() -> tab.loadUrl(url));
        waitForState(runner, tab, url, expected);
    }

    private static void waitForState(Instrumentation runner, WebView tab, String url, String expected) throws Exception {
        long until = android.os.SystemClock.elapsedRealtime() + 15000;
        String actual;
        do {
            CompletableFuture<String> state = new CompletableFuture<>();
            runner.runOnMainSync(() -> tab.evaluateJavascript(
                    "location.href === " + org.json.JSONObject.quote(url)
                            + " && document.readyState === 'complete' ? document.title + ':' + !!window.adRan : null",
                    state::complete));
            actual = state.get(5, TimeUnit.SECONDS);
            if (actual != null && !"null".equals(actual)) break;
            Thread.sleep(30);
        } while (android.os.SystemClock.elapsedRealtime() < until);
        assertEquals(expected, actual);
    }

    @Test public void clearingTheTabRemovesOnlyItsProfileCookies() throws Exception {
        Instrumentation runner = InstrumentationRegistry.getInstrumentation();
        String origin = "https://host.test/";
        CompletableFuture<Object> cleared = new CompletableFuture<>();
        runner.runOnMainSync(() -> {
            // No site is loaded. Exercise the same tab, callbacks and clear
            // command that Flutter uses, with a disconnected messenger.
            DownloadPage page = new DownloadPage(runner.getTargetContext(), new MethodChannel(MESSENGER, "test"));
            WebView tab = page.createTab();
            WebSettings settings = tab.getSettings();
            assertTrue(settings.getJavaScriptEnabled());
            assertFalse(settings.getAllowFileAccess());
            assertFalse(settings.getAllowContentAccess());
            assertTrue(settings.supportMultipleWindows());
            assertFalse(tab.getWebChromeClient().onCreateWindow(tab, false, true, null));
            CookieManager other = CookieManager.getInstance();
            CookieManager cookies = WebViewCompat.getProfile(tab).getCookieManager();
            other.setCookie(origin, "other=retained; Secure; HttpOnly");
            cookies.setCookie(origin, "tab=remove; Secure; HttpOnly");
            assertEquals("other=retained", other.getCookie(origin));
            assertEquals("tab=remove", cookies.getCookie(origin));
            String file = "https://files.host.test/download/one";
            cookies.setCookie(file, "download_session=parent; Secure; Domain=host.test; Path=/");
            cookies.setCookie(file, "pd_auth_key=private; Secure; HttpOnly; Path=/");
            cookies.setCookie(file, "__Host-download_session=persistent; Secure; Max-Age=600; Path=/");
            assertNull(DownloadPage.downloadSession(tab, file, file));
            cookies.setCookie(file, "download_session=fixture; Secure; HttpOnly; Path=/download");
            assertEquals("download_session=fixture", DownloadPage.downloadSession(tab, file, file));
            assertNull(DownloadPage.downloadSession(tab, origin, file));
            assertNull(DownloadPage.downloadSession(tab, file, "https://files.host.test/elsewhere"));
            assertNull(DownloadPage.downloadSession(tab, file, "https://asmr.one/download/one"));
            assertNull(DownloadPage.downloadSession(tab, file, "https://ouo.press/download/one"));
            page.onMethodCall(new MethodCall("clear", null), new MethodChannel.Result() {
                public void success(Object result) {
                    assertEquals("other=retained", other.getCookie(origin));
                    assertNull(cookies.getCookie(origin));
                    page.dispose();
                    cleared.complete(result);
                }
                public void error(String code, String message, Object details) { cleared.complete(false); }
                public void notImplemented() { cleared.complete(false); }
            });
        });
        assertEquals(true, cleared.get(30, TimeUnit.SECONDS));
    }
}
