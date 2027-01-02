package com.meteor.kikoeruflutter;

import java.net.URI;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/** Opt-in by top-level host for the lifetime of one download tab. */
final class DownloadAdFilter {
    // WebView reads the policy on its interception thread.
    private final Set<String> enabledSites = ConcurrentHashMap.newKeySet();
    private volatile String pageHost;

    void pageChanged(String host) {
        pageHost = host;
    }

    void setEnabled(String host, boolean enabled) {
        if (enabled) enabledSites.add(host);
        else enabledSites.remove(host);
    }

    boolean blocks(String host, String url, Map<String, String> headers) {
        String site = pageHost;
        if (site == null || site.equals(host) || !enabledSites.contains(site)) return false;

        // Exact ad script endpoints from Google's AdSense and Publisher Tag
        // documentation. No third-party filter list or code is bundled.
        boolean adsense = host.equals("pagead2.googlesyndication.com");
        if (!adsense && !host.equals("securepubads.g.doubleclick.net")) return false;
        String path = URI.create(url).getRawPath();
        if (!"/tag/js/gpt.js".equals(path)
                && !(adsense && "/pagead/js/adsbygoogle.js".equals(path))) return false;

        // Redirects and referrer policies can hide the originating host.
        // Leave the request alone when it can't be scoped to this site.
        for (Map.Entry<String, String> header : headers.entrySet()) {
            if ("Referer".equalsIgnoreCase(header.getKey())) {
                return site.equals(DownloadOrigin.host(header.getValue()));
            }
        }
        return false;
    }

    void clear() {
        pageHost = null;
        enabledSites.clear();
    }
}
