package com.meteor.kikoeruflutter;

import android.content.Context;
import android.graphics.Bitmap;
import android.os.Build;
import android.os.Message;
import android.view.View;
import android.webkit.ConsoleMessage;
import android.webkit.PermissionRequest;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.URLUtil;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;

import androidx.webkit.CookieManagerCompat;
import androidx.webkit.Profile;
import androidx.webkit.ProxyConfig;
import androidx.webkit.ProxyController;
import androidx.webkit.ScriptHandler;
import androidx.webkit.WebStorageCompat;
import androidx.webkit.WebSettingsCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import androidx.webkit.WebViewRenderProcess;
import androidx.webkit.WebViewRenderProcessClient;

import java.util.Arrays;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.HashMap;
import java.util.Set;
import java.util.List;
import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.StandardMessageCodec;
import io.flutter.plugin.platform.PlatformView;
import io.flutter.plugin.platform.PlatformViewFactory;

/** One tab. The channel belongs to Flutter, never to page JavaScript. */
final class DownloadPage implements PlatformView, MethodChannel.MethodCallHandler {
    static final class Factory extends PlatformViewFactory {
        private final BinaryMessenger messenger;
        Factory(BinaryMessenger messenger) {
            super(StandardMessageCodec.INSTANCE);
            this.messenger = messenger;
        }

        @Override public PlatformView create(Context context, int id, Object args) {
            return new DownloadPage(context, new MethodChannel(messenger, "hiraukan/download-page/" + id));
        }
    }

    private final FrameLayout root;
    private final MethodChannel channel;
    private final DownloadAdFilter adFilter = new DownloadAdFilter();
    private WebView tab;
    private String downloadTarget;
    private final List<ScriptHandler> scripts = new ArrayList<>();
    private final Map<String, Set<String>> scriptOrigins = new HashMap<>();
    private final Set<String> reported = new HashSet<>();
    private boolean popupReported;
    private int generation;
    private static boolean overridingProxy;
    private static boolean clearing;

    DownloadPage(Context context, MethodChannel channel) {
        this.channel = channel;
        root = new FrameLayout(context);
        channel.setMethodCallHandler(this);
    }

    @Override public View getView() { return root; }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        try {
            switch (call.method) {
                case "open":
                    String url = call.arguments instanceof String ? (String) call.arguments : call.argument("url");
                    if (tab != null || clearing || !DownloadOrigin.start(url)
                            || !WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
                            || !WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
                        result.success(false);
                        return;
                    }
                    createTab();
                    if (call.arguments instanceof Map) install(call.argument("scripts"));
                    route(url, result);
                    return;
                case "reroute":
                    route(null, result);
                    return;
                case "scripts":
                    install(call.argument("scripts"));
                    tab.reload();
                    break;
                case "adFilter":
                    String site = tab == null ? null : DownloadOrigin.host(tab.getUrl());
                    if (site == null || !site.equals(call.argument("host"))) {
                        result.success(false);
                        return;
                    }
                    adFilter.setEnabled(site, Boolean.TRUE.equals(call.argument("enabled")));
                    break;
                case "current":
                    String current = tab == null ? null : tab.getUrl();
                    result.success(DownloadOrigin.host(current) == null ? null : current);
                    return;
                case "downloadSession":
                    String target = downloadTarget;
                    downloadTarget = null;
                    result.success(target != null && target.equals(call.arguments) && tab != null
                            ? downloadSession(tab, tab.getUrl(), target) : null);
                    return;
                case "back":
                    if (tab == null || !tab.canGoBack()) {
                        result.success(false);
                        return;
                    }
                    tab.goBack();
                    break;
                case "forward":
                    if (tab == null || !tab.canGoForward()) {
                        result.success(false);
                        return;
                    }
                    tab.goForward();
                    break;
                case "reload":
                    if (tab != null) tab.reload();
                    break;
                case "clear":
                    if (tab == null || clearing) {
                        result.success(false);
                        return;
                    }
                    Profile profile = WebViewCompat.getProfile(tab);
                    destroy();
                    clearing = true;
                    WebStorageCompat.deleteBrowsingData(profile.getWebStorage(), () -> {
                        clearing = false;
                        result.success(true);
                    });
                    return;
                default:
                    result.notImplemented();
                    return;
            }
            result.success(true);
        } catch (RuntimeException | LinkageError ignored) {
            if ("clear".equals(call.method)) clearing = false;
            destroy();
            result.success(false);
        }
    }

    private void route(String url, MethodChannel.Result result) {
        int request = ++generation;
        final int port;
        try {
            port = DownloadNetwork.port(root.getContext());
        } catch (java.io.IOException | RuntimeException e) {
            result.success(false);
            return;
        }
        Runnable ready = () -> {
            if (request != generation || tab == null) { result.success(false); return; }
            channel.invokeMethod("network", port == 0 ? "default" : "outside");
            if (url != null) tab.loadUrl(url);
            else tab.reload();
            result.success(true);
        };
        try {
            if (port == 0 && !overridingProxy) { ready.run(); return; }
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) {
                result.success(false);
                return;
            }
            // ProxyController is WebView-wide. This is the app's only WebView;
            // it does not change the process binding or the catalog HTTP pool.
            ProxyController controller = ProxyController.getInstance();
            if (port == 0) {
                controller.clearProxyOverride(root::post, ready);
                overridingProxy = false;
            } else {
                controller.setProxyOverride(proxy(port), root::post, ready);
                overridingProxy = true;
            }
        } catch (RuntimeException e) {
            result.success(false);
        }
    }

    static ProxyConfig proxy(int port) {
        return new ProxyConfig.Builder().addProxyRule("http://127.0.0.1:" + port)
                .removeImplicitRules().build();
    }

    // getCookie() omits scope and expiry, and can include parent-domain or
    // login cookies. Fail closed unless WebView supplies the full attributes.
    static String downloadSession(WebView view, String page, String target) {
        String host = DownloadOrigin.host(target);
        if (host == null || !host.equals(DownloadOrigin.host(page))
                || host.matches("(?:.*\\.)?ouo\\.(?:io|press)")
                || !WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) return null;
        try {
            List<String> cookies = CookieManagerCompat.getCookieInfo(
                    WebViewCompat.getProfile(view).getCookieManager(), target);
            String session = null;
            for (String cookie : cookies) {
                String[] parts = cookie.split(";\\s*");
                if (!parts[0].matches("(?:__Host-)?download_session=[A-Za-z0-9._~%+=/-]{1,4096}")) continue;
                boolean secure = false, exact = false, temporary = true;
                for (int i = 1; i < parts.length; i++) {
                    String attr = parts[i].toLowerCase(java.util.Locale.ROOT);
                    if (attr.equals("secure")) secure = true;
                    if (attr.equals("domain=" + host)) exact = true;
                    if (attr.startsWith("expires=") || attr.startsWith("max-age=")
                            || attr.equals("partitioned")) temporary = false;
                }
                if (secure && exact && temporary) {
                    if (session != null) return null;
                    session = parts[0];
                }
            }
            return session;
        } catch (RuntimeException | LinkageError ignored) {
            return null;
        }
    }

    void install(List<Map<String, Object>> rules) {
        for (ScriptHandler script : scripts) script.remove();
        scripts.clear();
        scriptOrigins.clear();
        reported.clear();
        if (rules == null || rules.isEmpty()) return;
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
                || !WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROCESS)
                || !WebViewCompat.isMultiProcessEnabled()
                || !WebViewFeature.isFeatureSupported(WebViewFeature.WEB_VIEW_RENDERER_CLIENT_BASIC_USAGE)
                || !WebViewFeature.isFeatureSupported(WebViewFeature.WEB_VIEW_RENDERER_TERMINATE)) {
            channel.invokeMethod("unsupportedScripts", null);
            return;
        }
        // Scripts can block the JS thread, including its timers. Let Android
        // detect an unresponsive renderer outside that process.
        WebViewCompat.setWebViewRenderProcessClient(tab, new WebViewRenderProcessClient() {
            @Override public void onRenderProcessUnresponsive(WebView view, WebViewRenderProcess process) {
                if (view != tab || scripts.isEmpty() || process == null) return;
                String host = DownloadOrigin.host(view.getUrl());
                if (host == null || !scriptOrigins.values().stream().anyMatch(s -> s.contains("https://" + host))) return;
                channel.invokeMethod("scriptHang", host);
                process.terminate();
            }

            @Override public void onRenderProcessResponsive(WebView view, WebViewRenderProcess process) {}
        });
        for (Map<String, Object> rule : rules) {
            Set<String> origins = new HashSet<>();
            for (Object host : (List<?>) rule.get("hosts")) {
                String origin = "https://" + host;
                if (host instanceof String && host.equals(DownloadOrigin.host(origin))) origins.add(origin);
            }
            if (!origins.isEmpty()) {
                scriptOrigins.put((String) rule.get("key"), origins);
                scripts.add(WebViewCompat.addDocumentStartJavaScript(tab, (String) rule.get("code"), origins));
            }
        }
    }

    @SuppressWarnings("deprecation")
    WebView createTab() {
        tab = new WebView(root.getContext());
        WebViewCompat.setProfile(tab, "hiraukan-downloads");
        tab.setSaveEnabled(false);
        if (Build.VERSION.SDK_INT >= 26)
            tab.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        WebSettings settings = tab.getSettings();
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_AUTHENTICATION))
            WebSettingsCompat.setWebAuthenticationSupport(settings, WebSettingsCompat.WEB_AUTHENTICATION_SUPPORT_NONE);
        WebViewCompat.getProfile(tab).getCookieManager().setAcceptThirdPartyCookies(tab, false);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setAllowFileAccessFromFileURLs(false);
        settings.setAllowUniversalAccessFromFileURLs(false);
        settings.setGeolocationEnabled(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setSupportMultipleWindows(true);
        settings.setJavaScriptCanOpenWindowsAutomatically(false);
        settings.setDomStorageEnabled(true);
        settings.setJavaScriptEnabled(true);
        tab.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onCreateWindow(WebView view, boolean dialog, boolean gesture, Message msg) {
                if (!popupReported) channel.invokeMethod("blocked", null);
                popupReported = true;
                return false;
            }
            @Override public void onPermissionRequest(PermissionRequest request) { request.deny(); }
            @Override public boolean onConsoleMessage(ConsoleMessage message) {
                // Page-controlled, diagnostic only. Never forward source,
                // exception text, page URLs or arbitrary console messages.
                String text = message.message();
                if (tab == null || text == null || text.length() > 96 || !text.startsWith("hiraukan-script:")) return true;
                String[] parts = text.split(":", -1);
                if (parts.length != 3 || !parts[2].matches("run|api|limit")) return true;
                Set<String> sites = scriptOrigins.get(parts[1]);
                if (sites != null && sites.contains("https://" + DownloadOrigin.host(tab.getUrl())) && reported.add(text))
                    channel.invokeMethod("scriptError", Arrays.asList(parts[1], parts[2]));
                return true;
            }
        });
        tab.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                if (DownloadOrigin.host(request.getUrl().toString()) != null) return false;
                if (request.isForMainFrame()) channel.invokeMethod("blocked", null);
                return true;
            }

            @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                String url = request.getUrl().toString();
                String host = DownloadOrigin.host(url);
                boolean mainFrame = request.isForMainFrame();
                // Subresources can arrive before the UI's navigation callbacks.
                if (mainFrame) adFilter.pageChanged(host);
                if (host == null) return new WebResourceResponse("text/plain", "UTF-8", null);
                if (!mainFrame && adFilter.blocks(host, url, request.getRequestHeaders())) {
                    return new WebResourceResponse("text/plain", "UTF-8", 204, "No Content", null, null);
                }
                return null;
            }

            @Override public void onPageStarted(WebView view, String url, Bitmap icon) {
                if (view != tab) return;
                downloadTarget = null;
                popupReported = false;
                reported.clear();
                if (DownloadOrigin.host(url) == null) {
                    view.stopLoading();
                    channel.invokeMethod("blocked", null);
                }
            }

            @Override public void onPageCommitVisible(WebView view, String url) {
                if (view == tab) channel.invokeMethod("host", DownloadOrigin.host(url));
            }

            @Override public void doUpdateVisitedHistory(WebView view, String url, boolean reload) {
                if (view == tab && DownloadOrigin.host(url) != null) channel.invokeMethod("location", url);
            }

            @Override public void onReceivedError(WebView view, WebResourceRequest req, WebResourceError err) {
                if (view == tab && req.isForMainFrame()) channel.invokeMethod("failed", null);
            }

            @Override public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
                if (view == tab) {
                    destroy();
                    channel.invokeMethod("unavailable", null);
                }
                return true;
            }
        });
        tab.setDownloadListener((target, agent, disposition, mime, length) -> {
            if (tab == null) return;
            if (DownloadOrigin.host(target) == null) {
                channel.invokeMethod("blocked", null);
                return;
            }
            try {
                String guess = URLUtil.guessFileName(target, disposition, mime);
                String path = android.net.Uri.parse(target).getLastPathSegment();
                String name = DownloadName.suggest(tab.getUrl(), tab.getTitle(), target, disposition, mime,
                        DownloadName.supported(path) ? path : guess);
                downloadTarget = DownloadOrigin.host(target).equals(DownloadOrigin.host(tab.getUrl())) ? target : null;
                channel.invokeMethod("download", Arrays.asList(target, name, length, downloadTarget != null
                        && WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)));
            } catch (RuntimeException ignored) {
                channel.invokeMethod("blocked", null);
            }
        });
        root.addView(tab);
        return tab;
    }

    private void destroy() {
        generation++;
        adFilter.clear();
        downloadTarget = null;
        scripts.clear();
        scriptOrigins.clear();
        WebView old = tab;
        tab = null;
        if (old == null) return;
        root.removeView(old);
        old.destroy();
    }

    @Override public void dispose() {
        channel.setMethodCallHandler(null);
        destroy();
    }
}
