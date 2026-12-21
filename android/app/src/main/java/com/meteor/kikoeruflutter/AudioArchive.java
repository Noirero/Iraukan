package com.meteor.kikoeruflutter;

import android.media.MediaExtractor;
import android.media.MediaFormat;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.ArrayDeque;
import java.util.Locale;
import java.util.Map;
import java.util.function.BooleanSupplier;
import java.util.function.LongConsumer;
import java.util.regex.Pattern;
import java.util.zip.CRC32;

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
        return text.matches("cancelled|unsafe|limit|space|audio|empty|volume|checksum") ? text : "invalid";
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
        boolean zip = name.toLowerCase(Locale.ROOT).endsWith(".zip");
        ArrayDeque<Long> checks = zip ? null : rarChecks(file);
        long reader = Archive.readNew();
        try {
            Archive.readSupportFilterNone(reader);
            if (zip) {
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
                Long expected = checks == null ? null : checks.poll();
                if (checks != null && expected == null) throw new IOException();
                if (type == ArchiveEntry.AE_IFDIR) continue;
                if (type != ArchiveEntry.AE_IFREG) throw new IOException("unsafe");
                if (expected != null && expected < 0) throw new IOException("checksum");
                String base = path.substring(path.lastIndexOf('/') + 1);
                boolean nested = base.matches("(?i).+\\.(zip|rar)");
                boolean audio = AUDIO.matcher(base).matches();
                long size = ArchiveEntry.size(entry);
                check(size);
                if (audio && files.size() >= 512) throw new IOException("limit");
                File out = new File(temp, count + ".downloading");
                if ((nested || audio) && !out.createNewFile()) throw new IOException("unsafe");
                long written = 0;
                CRC32 crc = expected == null ? null : new CRC32();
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
                        if (crc != null) {
                            ByteBuffer data = buffer.duplicate();
                            data.flip();
                            crc.update(data);
                        }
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
                if (written != size || (crc != null && crc.getValue() != expected)) throw new IOException();
                if (nested) {
                    read(out, base, depth + 1);
                    if (!out.delete()) throw new IOException();
                } else if (audio) {
                    requireAudio(out);
                    files.put(out.getName(), base.replaceAll("[?&#=]", "_"));
                }
            }
            if (checks != null && !checks.isEmpty()) throw new IOException();
        } finally {
            Archive.free(reader);
        }
    }

    // libarchive 3.8.1's RAR5 stored-member path can return EOF without
    // checking the data CRC. Read only bounded block prefixes, never paths
    // or payloads. libarchive remains responsible for decoding each member.
    private ArrayDeque<Long> rarChecks(File file) throws IOException {
        try (RandomAccessFile in = new RandomAccessFile(file, "r")) {
            if (in.readInt() != 0x52617221 || in.readUnsignedShort() != 0x1a07) throw new IOException();
            int version = in.readUnsignedByte();
            if (version == 0) {
                in.seek(10); // RAR4 main header flags
                int flags = in.readUnsignedByte();
                if ((flags & 0x80) != 0) throw new IOException("password");
                if ((flags & 1) != 0) throw new IOException("volume");
                return null;
            }
            if (version != 1 || in.readUnsignedByte() != 0) throw new IOException();
            ArrayDeque<Long> result = new ArrayDeque<>();
            for (int i = 0; i < 8192; i++) {
                if (cancelled.getAsBoolean()) throw new IOException("cancelled");
                in.readInt(); // block header CRC is checked by the decoder
                long length = vint(in);
                if (length < 2 || length > 2_097_152) throw new IOException("limit");
                long end = in.getFilePointer() + length;
                long type = vint(in), flags = vint(in);
                if ((flags & 24) != 0) throw new IOException("volume");
                if ((flags & 1) != 0) vint(in);
                long data = (flags & 2) != 0 ? vint(in) : 0;
                if (data > in.length() - end) throw new IOException();
                if (type == 4) throw new IOException("password");
                if (type == 1 && (vint(in) & 1) != 0) throw new IOException("volume");
                if (type == 2) {
                    if (result.size() >= 4096) throw new IOException("limit");
                    long attributes = vint(in);
                    vint(in); // unpacked length
                    vint(in); // OS attributes
                    if ((attributes & 2) != 0) in.readInt();
                    long crc = (attributes & 4) != 0 ? Integer.toUnsignedLong(Integer.reverseBytes(in.readInt())) : -1;
                    result.add(crc);
                }
                if (in.getFilePointer() > end) throw new IOException();
                if (type == 5) return result;
                in.seek(end + data);
            }
            throw new IOException("limit");
        }
    }

    private static long vint(RandomAccessFile in) throws IOException {
        long value = 0;
        for (int shift = 0; shift < 63; shift += 7) {
            int b = in.readUnsignedByte();
            value |= (long) (b & 127) << shift;
            if (b < 128) return value;
        }
        throw new IOException();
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
