package com.meteor.kikoeruflutter;

import static org.junit.Assert.*;

import android.app.Instrumentation;
import android.webkit.CookieManager;
import android.webkit.WebSettings;
import android.webkit.WebView;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.webkit.WebViewCompat;
import java.nio.ByteBuffer;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.Test;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public class DownloadPageTest {
    @Test public void rejectsAmbiguousAndLocalNavigations() {
        assertTrue(DownloadOrigin.start("https://ouo.io/fixture"));
        assertTrue(DownloadOrigin.start("https://ouo.press/a?b=1"));
        assertFalse(DownloadOrigin.start("https://ouo.io.example.org/x"));
        assertEquals("host.test", DownloadOrigin.host("https://host.test/file"));
        for (String bad : new String[] {"file:///x", "javascript:alert(1)", "content://provider/x",
                "http://host.test/", "intent://host.test/", "https://host.test@evil.test/x",
                "https://host.test\\@evil.test/", "https://127.0.0.1/x", "https://[::1]/",
                "https://api.asmr.one/", "https://localhost/", "https://host.test:1234/"}) {
            assertNull(bad, DownloadOrigin.host(bad));
        }
    }

    @Test public void clearingTheTabRemovesOnlyItsProfileCookies() throws Exception {
        Instrumentation runner = InstrumentationRegistry.getInstrumentation();
        String origin = "https://host.test/";
        CompletableFuture<Object> cleared = new CompletableFuture<>();
        runner.runOnMainSync(() -> {
            // No site is loaded. Exercise the same tab, callbacks and clear
            // command that Flutter uses, with a disconnected messenger.
            BinaryMessenger messenger = new BinaryMessenger() {
                public void send(String name, ByteBuffer data) {}
                public void send(String name, ByteBuffer data, BinaryReply reply) {}
                public void setMessageHandler(String name, BinaryMessageHandler handler) {}
            };
            DownloadPage page = new DownloadPage(runner.getTargetContext(), new MethodChannel(messenger, "test"));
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
