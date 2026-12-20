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

import androidx.webkit.Profile;
import androidx.webkit.WebStorageCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;

import java.util.Arrays;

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
    private WebView tab;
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
                    String url = (String) call.arguments;
                    if (tab != null || clearing || !DownloadOrigin.start(url)
                            || !WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
                            || !WebViewFeature.isFeatureSupported(WebViewFeature.DELETE_BROWSING_DATA)) {
                        result.success(false);
                        return;
                    }
                    createTab().loadUrl(url);
                    break;
                case "back":
                    if (tab == null || !tab.canGoBack()) {
                        result.success(false);
                        return;
                    }
                    tab.goBack();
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

    @SuppressWarnings("deprecation")
    WebView createTab() {
        tab = new WebView(root.getContext());
        WebViewCompat.setProfile(tab, "hiraukan-downloads");
        tab.setSaveEnabled(false);
        if (Build.VERSION.SDK_INT >= 26)
            tab.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        WebSettings settings = tab.getSettings();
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
                channel.invokeMethod("blocked", null);
                return false;
            }
            @Override public void onPermissionRequest(PermissionRequest request) { request.deny(); }
            @Override public boolean onConsoleMessage(ConsoleMessage message) { return true; }
        });
        tab.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                if (DownloadOrigin.host(request.getUrl().toString()) != null) return false;
                if (request.isForMainFrame()) channel.invokeMethod("blocked", null);
                return true;
            }

            @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                return DownloadOrigin.host(request.getUrl().toString()) != null
                        ? null : new WebResourceResponse("text/plain", "UTF-8", null);
            }

            @Override public void onPageStarted(WebView view, String url, Bitmap icon) {
                if (view != tab) return;
                if (DownloadOrigin.host(url) == null) {
                    view.stopLoading();
                    channel.invokeMethod("blocked", null);
                }
            }

            @Override public void onPageCommitVisible(WebView view, String url) {
                if (view == tab) channel.invokeMethod("host", DownloadOrigin.host(url));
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
                String name = URLUtil.guessFileName(target, disposition, mime);
                channel.invokeMethod("download", Arrays.asList(target, name, length));
            } catch (RuntimeException ignored) {
                channel.invokeMethod("blocked", null);
            }
        });
        root.addView(tab);
        return tab;
    }

    private void destroy() {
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
