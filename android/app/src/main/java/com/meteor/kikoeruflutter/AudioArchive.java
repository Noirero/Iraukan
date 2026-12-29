package com.meteor.kikoeruflutter;

import android.content.ContentResolver;
import android.database.Cursor;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.net.Uri;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.CharacterCodingException;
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
import me.zhanghai.android.libarchive.ArchiveException;

/** Never extract to archive paths. Even a nested archive gets only a
 * generated temporary file. Charge every expanded byte to the same budget. */
final class AudioArchive {
    private static final long MAX_BYTES = 4L << 30, RESERVE = 256L << 20;
    private static final Pattern AUDIO = Pattern.compile("(?i).+\\.(mp3|wav|flac|m4a|aac|ogg|opus)");
    private static final Pattern IMAGE = Pattern.compile("(?i).+\\.(jpg|jpeg|png|gif|webp|bmp)");
    private static final Pattern TEXT = Pattern.compile("(?i).+\\.(txt|md|srt|vtt|lrc)");
    private static final Pattern UNSAFE = Pattern.compile("[\\\\:\\x00-\\x1f\\x7f\\u202a-\\u202e\\u2066-\\u2069]");
    private final File temp;
    private final BooleanSupplier cancelled;
    private final LongConsumer progress;
    private final Map<String, String> files = new LinkedHashMap<>();
    private int count, audioCount;
    private long expanded, reported;

    AudioArchive(File temp, BooleanSupplier cancelled, LongConsumer progress) {
        this.temp = temp;
        this.cancelled = cancelled;
        this.progress = progress;
    }

    static String reason(Throwable e) {
        if (e instanceof java.io.EOFException) return "truncated";
        if (e instanceof CharacterCodingException) return "encoding";
        if (e instanceof LinkageError) return "decoder";
        String text = String.valueOf(e.getMessage()).toLowerCase(Locale.ROOT);
        if (text.contains("pathname cannot be converted")) return "encoding";
        if (text.contains("truncated") || text.contains("failed to read full header")) return "truncated";
        if (text.contains("multi-volume")) return "volume";
        if (text.contains("no space") || text.contains("enospc")) return "space";
        if (e instanceof java.io.FileNotFoundException || e instanceof SecurityException) return "storage";
        if (text.contains("password") || text.contains("passphrase") || text.contains("encrypt")) return "password";
        if (text.equals("checksum")) return "checksum";
        if (text.contains("crc") || text.contains("checksum")) return "crc";
        if (text.contains("rar solid archive support unavailable")) return "rar4solid";
        if (text.contains("declared dictionary size is not supported")) return "dictionary";
        if (text.contains("unsupported") || text.contains("not supported") || text.contains("unavailable")
                || text.contains("solid") || text.contains("compression method")
                || text.contains("no support for rar vm")) return "compression";
        if (text.matches("cancelled|unsafe|limit|space|audio|empty|volume|compression|truncated|folder|locked|storage"))
            return text;
        return e instanceof ArchiveException ? "decode" : "invalid";
    }

    Map<String, String> extract(File source) throws IOException {
        if (!temp.isDirectory() || !source.isFile()) throw new IOException("storage");
        read(source, source.getName(), "", 0);
        if (audioCount == 0) throw new IOException("empty");
        return files;
    }

    private void check(long size) throws IOException {
        if (cancelled.getAsBoolean()) throw new IOException("cancelled");
        if (size < 0 || size > MAX_BYTES - expanded) throw new IOException("limit");
        if (size + RESERVE > temp.getUsableSpace()) throw new IOException("space");
    }

    private static String safePath(String path) throws IOException {
        if (path == null || path.length() > 1024 || path.startsWith("/") || UNSAFE.matcher(path).find())
            throw new IOException("unsafe");
        StringBuilder result = new StringBuilder();
        int depth = 0;
        for (String part : path.split("/")) {
            if (part.equals("..")) throw new IOException("unsafe");
            if (part.isEmpty() || part.equals(".")) continue;
            if (++depth > 32) throw new IOException("limit");
            if (part.trim().isEmpty()) throw new IOException("unsafe");
            if (result.length() > 0) result.append('/');
            result.append(part);
        }
        return result.toString();
    }

    private static long previewLimit(String name) {
        if (IMAGE.matcher(name).matches()) return 16L << 20;
        if (TEXT.matcher(name).matches()) return 2L << 20;
        return 0;
    }

    private void publish(File out, String path, boolean audio) throws IOException {
        if (audio) {
            if (++audioCount > 512) throw new IOException("limit");
            requireAudio(out);
        }
        files.put(out.getName(), path);
    }

    private void read(File file, String name, String prefix, int depth) throws IOException {
        if (depth > 3) throw new IOException("limit");
        boolean zip = name.toLowerCase(Locale.ROOT).endsWith(".zip");
        RarIndex checks = zip ? null : rarChecks(file);
        boolean rar4 = !zip && checks.rar4;
        long reader = Archive.readNew();
        try {
            Archive.readSupportFilterNone(reader);
            if (zip) {
                Archive.readSupportFormatZipSeekable(reader);
            } else if (rar4) {
                // WinRAR dual names decode through UTF-16BE. Request UTF-8
                // bytes on this reader rather than the device's locale.
                Archive.setCharset(reader, "UTF-8".getBytes(StandardCharsets.US_ASCII));
                Archive.readSupportFormatRar(reader);
            } else {
                Archive.readSupportFormatRar5(reader);
            }
            Archive.readOpenFileName(reader, file.getAbsolutePath().getBytes(StandardCharsets.UTF_8), 65536);
            ByteBuffer buffer = ByteBuffer.allocateDirect(65536);
            // 3.8.1 fails reading RR's service-only extra field even after
            // every file was decoded. Stop only at a verified QO/RR trailer.
            while (checks == null || !checks.recovery || !checks.crcs.isEmpty()) {
                long entry;
                try {
                    entry = Archive.readNextHeader(reader);
                } catch (ArchiveException e) {
                    // RAR5 can flag encryption and fail before returning an entry.
                    if (Archive.readHasEncryptedEntries(reader) > 0) throw new IOException("password", e);
                    throw e;
                }
                if (entry == 0) break;
                if (++count > 4096) throw new IOException("limit");
                if (ArchiveEntry.isEncrypted(entry) || Archive.readHasEncryptedEntries(reader) > 0)
                    throw new IOException("password");
                String member = safePath(rar4 ? rar4Path(entry) : ArchiveEntry.pathnameUtf8(entry));
                if (ArchiveEntry.symlink(entry) != null || ArchiveEntry.hardlink(entry) != null)
                    throw new IOException("unsafe");
                int type = ArchiveEntry.filetype(entry);
                Long expected = checks == null ? null : checks.crcs.poll();
                if (checks != null && expected == null) throw new IOException();
                if (type == ArchiveEntry.AE_IFDIR) continue;
                if (type != ArchiveEntry.AE_IFREG || member.isEmpty()) throw new IOException("unsafe");
                String path = safePath(prefix + member);
                String base = path.substring(path.lastIndexOf('/') + 1);
                boolean nested = base.matches("(?i).+\\.(zip|rar)");
                boolean audio = AUDIO.matcher(base).matches();
                long size = ArchiveEntry.size(entry);
                boolean keep = nested || audio || (size > 0 && size <= previewLimit(base));
                if (expected != null && expected < 0) {
                    if (nested || audio) throw new IOException("checksum");
                    keep = false;
                    expected = null;
                }
                check(size);
                File out = new File(temp, count + ".downloading");
                if (keep && !out.createNewFile()) throw new IOException("unsafe");
                long written = 0;
                CRC32 crc = expected == null ? null : new CRC32();
                try (FileOutputStream stream = keep ? new FileOutputStream(out) : null) {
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
                if (written != size) throw new IOException("truncated");
                if (crc != null && crc.getValue() != expected) throw new IOException("crc");
                if (nested) {
                    read(out, base, path + "/", depth + 1);
                    if (!out.delete()) throw new IOException();
                } else if (keep) {
                    publish(out, path, audio);
                }
            }
            if (checks != null && !checks.crcs.isEmpty()) throw new IOException("truncated");
        } finally {
            Archive.free(reader);
        }
    }

    private static String rar4Path(long entry) throws IOException {
        // pathnameUtf8() can still be null after a successful conversion.
        byte[] bytes = ArchiveEntry.pathname(entry);
        if (bytes == null) throw new CharacterCodingException();
        return StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString();
    }

    // A tree grant is not a disk path. Copy only the selected resources to
    // generated staging names; never retain a URI or request a write grant.
    Map<String, String> importFolder(ContentResolver resolver, Uri tree) throws IOException {
        progress.accept(0);
        String id = DocumentsContract.getTreeDocumentId(tree);
        Uri root = DocumentsContract.buildDocumentUriUsingTree(tree, id);
        String name;
        try (Cursor row = resolver.query(root, new String[]{Document.COLUMN_DISPLAY_NAME}, null, null, null)) {
            if (row == null || !row.moveToFirst()) throw new IOException("folder");
            name = segment(row.getString(0));
        }
        copyFolder(resolver, tree, id, name);
        if (audioCount == 0) throw new IOException("empty");
        return files;
    }

    private static String segment(String name) throws IOException {
        if (name == null || name.contains("/") || safePath(name).isEmpty()) throw new IOException("unsafe");
        return name;
    }

    private void copyFolder(ContentResolver resolver, Uri tree, String id, String prefix) throws IOException {
        Uri children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id);
        String[] columns = {Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE};
        try (Cursor rows = resolver.query(children, columns, null, null, null)) {
            if (rows == null) throw new IOException("folder");
            while (rows.moveToNext()) {
                if (++count > 4096) throw new IOException("limit");
                check(0);
                String childId = rows.getString(0);
                String name = segment(rows.getString(1));
                String path = safePath(prefix + "/" + name);
                if (Document.MIME_TYPE_DIR.equals(rows.getString(2))) {
                    copyFolder(resolver, tree, childId, path);
                    continue;
                }
                boolean audio = AUDIO.matcher(name).matches();
                long max = audio ? MAX_BYTES : previewLimit(name);
                if (max == 0) continue;
                File out = new File(temp, count + ".downloading");
                if (!out.createNewFile()) throw new IOException("unsafe");
                Uri uri = DocumentsContract.buildDocumentUriUsingTree(tree, childId);
                try (InputStream input = resolver.openInputStream(uri);
                     FileOutputStream output = new FileOutputStream(out)) {
                    if (input == null) throw new IOException("folder");
                    byte[] block = new byte[65536];
                    long written = 0;
                    for (int n; (n = input.read(block)) != -1;) {
                        check(n);
                        expanded += n;
                        written += n;
                        if (expanded - reported >= 4 * 1024 * 1024) {
                            progress.accept(expanded);
                            reported = expanded;
                        }
                        if (written > max) {
                            if (!out.delete()) throw new IOException("folder");
                            break;
                        }
                        output.write(block, 0, n);
                    }
                }
                if (out.exists()) publish(out, path, audio);
            }
        }
    }

    private static final class RarIndex {
        final ArrayDeque<Long> crcs = new ArrayDeque<>();
        boolean rar4, recovery;
    }

    // libarchive 3.8.1's stored-member path can return EOF without checking
    // the data CRC. Index one CRC per file header, including directory entries.
    private RarIndex rar4Checks(RandomAccessFile in) throws IOException {
        RarIndex result = new RarIndex();
        result.rar4 = true;
        ByteBuffer header = ByteBuffer.allocate(65535).order(ByteOrder.LITTLE_ENDIAN);
        long size = in.length();
        for (int i = 0; i < 8192; i++) {
            if (cancelled.getAsBoolean()) throw new IOException("cancelled");
            long start = in.getFilePointer();
            if (start == size && i > 0) return result; // RAR4 end marker is optional.
            in.readFully(header.array(), 0, 7);
            int type = header.get(2);
            int flags = Short.toUnsignedInt(header.getShort(3));
            int length = Short.toUnsignedInt(header.getShort(5));
            if (length < 7) throw new IOException();
            in.readFully(header.array(), 7, length - 7);
            if (type == 0x73 || type == 0x74 || type == 0x7b) {
                CRC32 crc = new CRC32();
                crc.update(header.array(), 2, length - 2);
                if ((short) crc.getValue() != header.getShort(0)) throw new IOException("crc");
            }
            if ((i == 0) != (type == 0x73)) throw new IOException();
            if (type == 0x73) {
                if (length < 13) throw new IOException();
                if ((flags & 0x80) != 0) throw new IOException("locked");
                if ((flags & 1) != 0) throw new IOException("volume");
            }
            if (type == 0x7b) {
                if ((flags & 1) != 0) throw new IOException("volume");
                return result;
            }
            long packed = 0;
            boolean fileBlock = type == 0x74 || type == 0x7a; // Includes service data.
            if (fileBlock || (flags & 0x8000) != 0) {
                if (length < 11) throw new IOException();
                packed = Integer.toUnsignedLong(header.getInt(7));
            }
            if (fileBlock && (flags & 0x100) != 0) {
                if (length < 40) throw new IOException();
                packed |= (long) header.getInt(32) << 32;
            }
            if (type == 0x74) {
                if (length < 32) throw new IOException();
                if ((flags & 3) != 0) throw new IOException("volume");
                if ((flags & 4) != 0) throw new IOException("password");
                if (result.crcs.size() >= 4096) throw new IOException("limit");
                result.crcs.add(Integer.toUnsignedLong(header.getInt(16)));
            }
            if (packed < 0 || packed > size - start - length) throw new IOException("truncated");
            in.seek(start + length + packed);
        }
        throw new IOException("limit");
    }

    private RarIndex rarChecks(File file) throws IOException {
        try (RandomAccessFile in = new RandomAccessFile(file, "r")) {
            if (in.readInt() != 0x52617221 || in.readUnsignedShort() != 0x1a07) throw new IOException();
            int version = in.readUnsignedByte();
            if (version == 0) return rar4Checks(in);
            if (version != 1 || in.readUnsignedByte() != 0) throw new IOException();
            RarIndex result = new RarIndex();
            boolean declaredRecovery = false, trailerEligible = false;
            for (int i = 0; i < 8192; i++) {
                if (cancelled.getAsBoolean()) throw new IOException("cancelled");
                int headerCrc = Integer.reverseBytes(in.readInt());
                long start = in.getFilePointer();
                long length = vint(in);
                if (length < 2 || length > 2_097_152) throw new IOException("limit");
                long end = in.getFilePointer() + length;
                long type = vint(in), flags = vint(in);
                if ((flags & 24) != 0) {
                    verifyHeader(in, start, end, headerCrc);
                    throw new IOException("volume");
                }
                long extra = (flags & 1) != 0 ? vint(in) : 0;
                long data = (flags & 2) != 0 ? vint(in) : 0;
                if (data > in.length() - end) throw new IOException("truncated");
                if (type == 4) {
                    verifyHeader(in, start, end, headerCrc);
                    throw new IOException("locked");
                }
                if (type == 1) {
                    verifyHeader(in, start, end, headerCrc);
                    long mainFlags = vint(in);
                    if ((mainFlags & 1) != 0) throw new IOException("volume");
                    declaredRecovery = (mainFlags & 8) != 0;
                }
                if (type == 2) {
                    if (result.crcs.size() >= 4096) throw new IOException("limit");
                    long attributes = vint(in);
                    vint(in); // unpacked length
                    vint(in); // OS attributes
                    if ((attributes & 2) != 0) in.readInt();
                    long crc = (attributes & 4) != 0 ? Integer.toUnsignedLong(Integer.reverseBytes(in.readInt())) : -1;
                    result.crcs.add(crc);
                    trailerEligible = declaredRecovery;
                }
                if (type == 5) {
                    verifyHeader(in, start, end, headerCrc);
                    if ((vint(in) & 1) != 0) throw new IOException("volume");
                    if (data != 0 || extra != 0 || in.getFilePointer() != end) throw new IOException();
                    return result;
                }
                if (result.recovery) throw new IOException();
                if (type != 2 && trailerEligible) {
                    trailerEligible = false;
                    if (type == 3 && (flags == 6 || flags == 7) && data > 0) {
                        verifyHeader(in, start, end, headerCrc);
                        // Stored data, no OS attributes, two-byte service name.
                        if (vint(in) == 0 && vint(in) == data && vint(in) == 0
                                && vint(in) == 0 && vint(in) <= 1 && vint(in) == 2) {
                            int service = in.readUnsignedShort();
                            trailerEligible = flags == 6 && service == 0x514f && in.getFilePointer() == end; // QO
                            // RR has a single service data field (7) with the recovery percentage.
                            result.recovery = flags == 7 && service == 0x5252 && extra == 3
                                    && end - in.getFilePointer() == extra && vint(in) == 2 && vint(in) == 7
                                    && vint(in) <= 100 && in.getFilePointer() == end;
                        }
                    }
                }
                if (in.getFilePointer() > end) throw new IOException();
                in.seek(end + data);
            }
            throw new IOException("limit");
        }
    }

    private static void verifyHeader(RandomAccessFile in, long start, long end, int expected) throws IOException {
        long position = in.getFilePointer();
        in.seek(start);
        byte[] bytes = new byte[(int) (end - start)];
        in.readFully(bytes);
        CRC32 crc = new CRC32();
        crc.update(bytes);
        if ((int) crc.getValue() != expected) throw new IOException("crc");
        in.seek(position);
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
        try (FileInputStream input = new FileInputStream(file)) {
            media.setDataSource(input.getFD());
            for (int i = 0; i < media.getTrackCount(); i++) {
                String mime = media.getTrackFormat(i).getString(MediaFormat.KEY_MIME);
                if (mime == null || !mime.startsWith("audio/")) continue;
                media.selectTrack(i);
                if (media.getSampleTime() >= 0) return;
            }
            throw new IOException("audio");
        } catch (IOException | RuntimeException e) {
            throw new IOException("audio", e);
        } finally {
            media.release();
        }
    }
}
