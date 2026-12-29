package com.meteor.kikoeruflutter;

import java.net.URLDecoder;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Prefer the host's actual filename over URLUtil's MIME-based .bin suffix. */
final class DownloadName {
    private static final Pattern UTF8 = Pattern.compile("(?i)(?:^|;)\\s*filename\\*\\s*=\\s*\"?utf-8'[^']*'([^\";]+)");
    private static final Pattern PLAIN = Pattern.compile("(?i)(?:^|;)\\s*filename\\s*=\\s*(?:\"([^\"]+)\"|([^;]+))");
    private static final Pattern FILE = Pattern.compile("(?i).+\\.(rar|zip|7z|mp3|wav|flac|m4a|aac|ogg|opus)$");

    static boolean supported(String name) { return name != null && FILE.matcher(name).matches(); }

    // Opaque Pixeldrain API links can have neither a suffix nor a filename.
    // Only suggest an explicit title suffix from the same site's file page.
    // The queue still verifies the bytes independently before publication.
    static String suggest(String page, String title, String target, String disposition, String mime, String guess) {
        String resolved = resolve(disposition, mime, guess);
        if (supported(resolved) || title == null || resolved.isEmpty()
                || !"pixeldrain.com".equals(DownloadOrigin.host(page))
                || !"pixeldrain.com".equals(DownloadOrigin.host(target))
                || !target.matches("https://pixeldrain\\.com/api/file/[a-zA-Z0-9_-]+(?:\\?.*)?")
                || (disposition != null && disposition.toLowerCase(Locale.ROOT).contains("filename"))
                || (mime != null && !mime.matches("(?i)(application/octet-stream|binary/octet-stream)?"))) {
            return resolved;
        }
        String candidate = title.trim().replaceFirst("(?i)\\s+[~|–-]\\s+pixeldrain$", "");
        return supported(candidate) ? resolve(null, null, candidate) : resolved;
    }

    static String resolve(String disposition, String mime, String guessed) {
        String name = guessed;
        if (disposition != null) {
            Matcher plain = PLAIN.matcher(disposition);
            if (plain.find()) name = plain.group(1) == null ? plain.group(2).trim() : plain.group(1);
            Matcher encoded = UTF8.matcher(disposition);
            if (encoded.find()) {
                try { name = URLDecoder.decode(encoded.group(1).replace("+", "%2B"), "UTF-8"); }
                catch (Exception ignored) { /* retain the plain fallback */ }
            }
        }
        if (name == null || name.length() > 512 || name.matches("(?s).*[\\\\/\\x00-\\x1f].*")) return "";
        name = name.trim().replaceAll("[?&#=<>:\"|*\\x7f\\u202a-\\u202e\\u2066-\\u2069]", "_");
        if (supported(name)) return name;
        String stem = name.replaceFirst("(?i)\\.(bin|dat)$", "");
        if (supported(stem)) return stem;
        if (!stem.contains(".") && mime != null) {
            switch (mime.toLowerCase(Locale.ROOT).split(";")[0]) {
                case "application/x-rar":
                case "application/x-rar-compressed":
                case "application/vnd.rar": return stem + ".rar";
                case "application/zip": return stem + ".zip";
            }
        }
        return name;
    }
}
