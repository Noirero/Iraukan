package com.meteor.kikoeruflutter;

import java.net.URI;
import java.util.Locale;
import java.util.regex.Pattern;

/** Reject ambiguous authorities before handing a navigation to WebView. */
final class DownloadOrigin {
    private static final Pattern DOMAIN = Pattern.compile("(?:[a-z0-9-]+\\.)+[a-z][a-z0-9-]+");

    static String host(String url) {
        if (url == null || url.length() > 16384) return null;
        try {
            URI uri = URI.create(url);
            if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null
                    || uri.getRawUserInfo() != null || (uri.getPort() != -1 && uri.getPort() != 443))
                return null;
            String host = uri.getHost().toLowerCase(Locale.ROOT);
            if (!DOMAIN.matcher(host).matches() || host.endsWith(".local") || host.endsWith(".localhost")
                    || host.matches("(?:.*\\.)?asmr(?:\\.one|-[123]00\\.com)")) return null;
            return host;
        } catch (IllegalArgumentException ignored) {
            return null;
        }
    }

    static boolean start(String url) {
        String host = host(url);
        return ("ouo.io".equals(host) || "ouo.press".equals(host)) && URI.create(url).getRawPath().length() > 1;
    }
}
