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
        name = name.trim().replaceAll("[?&#=]", "_");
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
