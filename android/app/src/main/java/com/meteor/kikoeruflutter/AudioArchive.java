package com.meteor.kikoeruflutter;

import android.media.MediaExtractor;
import android.media.MediaFormat;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.function.BooleanSupplier;
import java.util.function.LongConsumer;
import java.util.regex.Pattern;

import me.zhanghai.android.libarchive.Archive;
import me.zhanghai.android.libarchive.ArchiveEntry;

/** Never extract to archive paths. Even a nested archive gets only a
 * generated temporary file. Charge every expanded byte to the same budget. */
final class AudioArchive {
    private static final long MAX_BYTES = 4L << 30, RESERVE = 256L << 20;
    private static final Pattern AUDIO = Pattern.compile("(?i).+\\.(mp3|wav|flac|m4a|aac|ogg|opus)");
    private final File temp;
    private final BooleanSupplier cancelled;
    private final LongConsumer progress;
    private final Map<String, String> files = new LinkedHashMap<>();
    private int count;
    private long expanded, reported;

    AudioArchive(File temp, BooleanSupplier cancelled, LongConsumer progress) {
        this.temp = temp;
        this.cancelled = cancelled;
        this.progress = progress;
    }

    static String reason(Throwable e) {
        String text = String.valueOf(e.getMessage()).toLowerCase(Locale.ROOT);
        if (text.contains("password") || text.contains("passphrase") || text.contains("encrypt")) return "password";
        if (text.contains("no space")) return "space";
        return text.matches("cancelled|unsafe|limit|space|audio|empty") ? text : "invalid";
    }

    Map<String, String> extract(File source) throws IOException {
        if (!temp.isDirectory() || !source.isFile()) throw new IOException();
        read(source, source.getName(), 0);
        if (files.isEmpty()) throw new IOException("empty");
        return files;
    }

    private void check(long size) throws IOException {
        if (cancelled.getAsBoolean()) throw new IOException("cancelled");
        if (size < 0 || size > MAX_BYTES - expanded) throw new IOException("limit");
        if (size + RESERVE > temp.getUsableSpace()) throw new IOException("space");
    }

    private void read(File file, String name, int depth) throws IOException {
        if (depth > 3) throw new IOException("limit");
        long reader = Archive.readNew();
        try {
            Archive.readSupportFilterNone(reader);
            if (name.toLowerCase(Locale.ROOT).endsWith(".zip")) {
                Archive.readSupportFormatZipSeekable(reader);
            } else {
                Archive.readSupportFormatRar(reader);
                Archive.readSupportFormatRar5(reader);
            }
            Archive.readOpenFileName(reader, file.getAbsolutePath().getBytes(StandardCharsets.UTF_8), 65536);
            ByteBuffer buffer = ByteBuffer.allocateDirect(65536);
            for (long entry; (entry = Archive.readNextHeader(reader)) != 0;) {
                if (++count > 4096 || files.size() > 512) throw new IOException("limit");
                if (ArchiveEntry.isEncrypted(entry) || Archive.readHasEncryptedEntries(reader) > 0)
                    throw new IOException("password");
                String path = ArchiveEntry.pathnameUtf8(entry);
                if (path == null || path.length() > 1024 || path.startsWith("/")
                        || path.contains("\\") || path.contains(":") || path.matches("(?s).*[\\x00-\\x1f].*")
                        || ArchiveEntry.symlink(entry) != null || ArchiveEntry.hardlink(entry) != null)
                    throw new IOException("unsafe");
                for (String part : path.split("/")) {
                    if (part.equals("..")) throw new IOException("unsafe");
                }
                int type = ArchiveEntry.filetype(entry);
                if (type == ArchiveEntry.AE_IFDIR) continue;
                if (type != ArchiveEntry.AE_IFREG) throw new IOException("unsafe");
                String base = path.substring(path.lastIndexOf('/') + 1);
                boolean nested = base.matches("(?i).+\\.(zip|rar)");
                boolean audio = AUDIO.matcher(base).matches();
                long size = ArchiveEntry.size(entry);
                check(size);
                if (audio && files.size() >= 512) throw new IOException("limit");
                File out = new File(temp, count + ".downloading");
                if ((nested || audio) && !out.createNewFile()) throw new IOException("unsafe");
                long written = 0;
                try (FileOutputStream stream = nested || audio ? new FileOutputStream(out) : null) {
                    while (true) {
                        buffer.clear();
                        Archive.readData(reader, buffer);
                        int n = buffer.position();
                        if (n == 0) break;
                        if (cancelled.getAsBoolean()) throw new IOException("cancelled");
                        if (n > size - written) throw new IOException("limit");
                        written += n;
                        expanded += n;
                        if (stream != null) {
                            buffer.flip();
                            while (buffer.hasRemaining()) stream.getChannel().write(buffer);
                        }
                        if (expanded - reported >= 4 * 1024 * 1024) {
                            check(0);
                            progress.accept(expanded);
                            reported = expanded;
                        }
                    }
                }
                if (written != size) throw new IOException();
                if (nested) {
                    read(out, base, depth + 1);
                    if (!out.delete()) throw new IOException();
                } else if (audio) {
                    requireAudio(out);
                    files.put(out.getName(), base.replaceAll("[?&#=]", "_"));
                }
            }
        } finally {
            Archive.free(reader);
        }
    }

    private static void requireAudio(File file) throws IOException {
        MediaExtractor media = new MediaExtractor();
        try {
            media.setDataSource(file.getPath());
            for (int i = 0; i < media.getTrackCount(); i++) {
                String mime = media.getTrackFormat(i).getString(MediaFormat.KEY_MIME);
                if (mime == null || !mime.startsWith("audio/")) continue;
                media.selectTrack(i);
                if (media.getSampleTime() >= 0) return;
            }
            throw new IOException("audio");
        } finally {
            media.release();
        }
    }
}
