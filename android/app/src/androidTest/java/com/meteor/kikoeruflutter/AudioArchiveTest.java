package com.meteor.kikoeruflutter;

import static org.junit.Assert.*;

import android.content.ContentProvider;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;
import androidx.test.platform.app.InstrumentationRegistry;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.nio.file.Files;
import java.util.Base64;
import java.util.Map;
import java.util.zip.CRC32;
import java.util.zip.InflaterInputStream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;
import org.junit.Test;

public class AudioArchiveTest {
    private static byte[] zip(String name, byte[] bytes) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try (ZipOutputStream zip = new ZipOutputStream(out)) {
            zip.putNextEntry(new ZipEntry(name));
            zip.write(bytes);
        }
        return out.toByteArray();
    }

    private static Map<String,String> extract(byte[] bytes, String suffix, boolean cancel) throws IOException {
        File root = InstrumentationRegistry.getInstrumentation().getTargetContext().getCacheDir();
        File temp = Files.createTempDirectory(root.toPath(), "extract").toFile();
        try {
            File source = new File(temp, "fixture." + suffix);
            Files.write(source.toPath(), bytes);
            Map<String,String> result = new AudioArchive(temp, () -> cancel, n -> {}).extract(source);
            for (String name : result.keySet()) assertTrue(new File(temp, name).length() > 44);
            assertTrue(source.exists());
            return result;
        } finally {
            for (File file : temp.listFiles()) file.delete();
            temp.delete();
        }
    }

    @Test public void storedRarAndNestedZipYieldRealWav() throws Exception {
        // Synthetic RAR4: one stored, mono 8 kHz PCM silence sample (100 ms).
        String fixture = "eJwLSixSlGJnOD+hmIGBlwECXimVMDSoMuSwMYAxM7s/azBIXMSAlWFJIwNDol55YlmQp5tbClA23DHMNS23REEAqIARCB3kGRga7BgYmBgEGFISSxId2BhGwSgYBaNgFIwCssAR22oGB3YGACwfE1s=";
        byte[] rar = new InflaterInputStream(new ByteArrayInputStream(Base64.getDecoder().decode(fixture))).readAllBytes();
        assertTrue(extract(rar, "rar", false).containsValue("a.wav"));
        // Same PCM sample in a single-volume RAR5 stored member.
        String v5 = "eJwLSixSlGJnZDgqZWzEzMjA8Pj/CykxJqY3PCxveJY0M7H7swYzMLIm6pUnlgV5urmlsDEwhDuGuablligIMDAwMAKhgzwDQ4MdAwMTgwBDSmJJogNQzSgYBaNgFIyCUUAOkNxkZcrMysAAAORmE+s=";
        byte[] rar5 = new InflaterInputStream(new ByteArrayInputStream(Base64.getDecoder().decode(v5))).readAllBytes();
        assertTrue(extract(rar5, "rar", false).containsValue("a.wav"));
        rar5[100] ^= 1;
        reject(zip("corrupt.rar", rar5), false, "crc");
        byte[] nested = zip("folder/disc.zip", zip("disc/album.rar", rar));
        assertTrue(extract(nested, "zip", false).containsValue("folder/disc.zip/disc/album.rar/a.wav"));
        rar[10] |= 1;
        reject(zip("bad-flags.rar", rar), false, "crc");
        CRC32 header = new CRC32();
        header.update(rar, 9, 11);
        rar[7] = (byte) header.getValue();
        rar[8] = (byte) (header.getValue() >> 8);
        reject(zip("part1.rar", rar), false, "volume");
        reject(nested, true, "cancelled");
        reject(zip("more.zip", zip("more.zip", nested)), false, "limit");
    }

    @Test public void windowsRar4KeepsUnicodeFoldersAndChecksCompressedFiles() throws Exception {
        // Synthetic RAR 6.24 -ma4 -m3, with Win32 dual names (lossy ANSI
        // plus Unicode). Silent MPEG frames, text, one pixel and desktop.ini.
        String fixture = "eNoLSixSlGJnOD+hmIGBlwECPvwtOTDJj0EOyNQVZWBger8/bNmirKmxssaaDApAQXv7GCAyMNTLLTBmYFgV438wJIbh8/RVHyJiGAwYDBlW6THkMhQwAOU+pBvK8TRwvzm5xoht34cdyZmsyg+l+YxeJf95V3+FgcHiV8MHTqBdoQyyQGM9gJjJ1CXaF2KXAZJdmXlp+XolFSVw2yqLVlUExjBkMuQxrEpjyGfQYyhhWFUBJMBWCjKcftP5RKNRcBGXiUD2/7SMsvzVr77PU6/QWjgv4OUDoI1BDC5Aw0GYydiYqxBso4Euko2JRSV6BXnp6BYmMhQxrCoBWlcAsjkdYl1ngJ87L5cUF1Azr6eHSxCQZgRhDhYguVWGhwlIcXu6OIZU3EpO+cHPwMjKyKgu8TgNFNaern4u65wSmuZzgMNBHeQAkKseO2o9RQuHlNTi7JL8Ar3MvEy4s1IYVqUyFDNkg7yfD3SUHjBIVuUBCbDDeB099k3YvWERy+Eb1V/PnZBmPLJ3ohHju3mrXq9YY+avz3B63o9z+k8Vti8veTDJggEGQM5lANktYiDMIAALEdSIBhvfxk+KPnAIgvWVlAL16WHTxwnVB9UEVn3EtprBgZ0BAN4IxuI=";
        byte[] rar = new InflaterInputStream(new ByteArrayInputStream(Base64.getDecoder().decode(fixture))).readAllBytes();
        Map<String,String> files = extract(rar, "rar", false);
        assertEquals(3, files.size());
        assertTrue(files.containsValue("作品/音声/01.mp3"));
        assertTrue(files.containsValue("作品/特典/info.txt"));
        assertTrue(files.containsValue("作品/特典/art.png"));
        assertEquals(files, extract(java.util.Arrays.copyOf(rar, rar.length - 7), "rar", false));
        reject(zip("partial.rar", java.util.Arrays.copyOf(rar, 350)), false, "truncated");
        for (int offset : new int[]{20, 350}) { // Header CRC, then stored image data.
            byte[] broken = rar.clone();
            broken[offset] ^= 1;
            reject(zip("broken.rar", broken), false, "crc");
        }
        // RAR 6.24 -ma4 -s with the same silent track and text.
        reject(zip("solid.rar", Base64.getDecoder().decode("UmFyIRoHADvQcwgADQAAAAAAAADT03SAkCsALQAAAC0VAAAD779WpqJqlV0dMwYAgIEAADAxLm1wMwDwZzEeENAAj+TK7VFVBVNVCU1DAEgN8wDoYiOND8v3ifkTcmF7V/656zzzxAAAMnwAYq50kJAtAAoAAABIAAAAAzVEW02iapVdHTMIAICBAABpbmZvLnR4dADwZzEe+hOnkZU1e97P4cQ9ewBABwA=")), false, "rar4solid");
    }

    @Test public void encryptedRarHeadersAndFilesHaveDistinctReasons() throws Exception {
        // RAR4 and RAR5 with encrypted headers (-hp) or encrypted files (-p).
        reject(zip("headers5.rar", Base64.getDecoder().decode("UmFyIRoHAQBXyve0IQQAAAEPFH6fHD7XvJTqxMgACW2g/iOoMi/CJLUZjET0kMfM6q35eLQNrniiE8ffd1O6wbk8klNFtBH4AxJr4JGRGSqmfNvmg2X5q5CiTdSSZf2JtHUWWz/kez9BiQYX3RUirDPxZq5ybPuwau/mxwRY5yK+MEq6eJuoYdG+/7pFTSFITuQoYyUp3qYlThuhSmCISXkpwjMZu4/b0xyOYit1aClG84bnhZi+EEmUXzT2kD6TXMziMSCinzUXwP+393MJznd4mVDHE8Jp90+5PcHa2mAE2WEEg66aTC/+OxyeZJ9W39B7K1tga66LFv9IuUDD9Rb1glSXaB18kof18yTC")), false, "locked");
        reject(zip("headers.rar", Base64.getDecoder().decode("UmFyIRoHAM6Zc4AADQAAAAAAAABykC0AgdrmjfITItVcpI2mZbE9bAWliur35tXSHm0z4zP4Kta5+2J8/VnXaHwczuDPZ1RXu4+DH3WhR0EGY1KJ+ISAkobLTBp7UZEyZ3SRV7uaf2nJB0R+5dbzDC1OHQ31f/cAypdSoHKQLQCB2uaNrN7dzGcw22ehJq9R7ceEAg==")), false, "locked");
        reject(zip("file.rar", Base64.getDecoder().decode("UmFyIRoHAM+QcwAADQAAAAAAAAAIJHQklDsAIAAAAC0VAAAD779WpqJqlV0dMw4AgIEAAEFcQXVkaW9cMDEubXAzsLZk7ht4028A8GcxHq1IvpkIpm4Bee7oDMBrT0u9lF77i5B5neSKpwdzela9xD17AEAHAA==")), false, "password");
        reject(zip("file5.rar", Base64.getDecoder().decode("UmFyIRoHAQDz4YLrCwEFBwAGAQGAgIAArcwMDVICAzGgAAStKoCDAo1jOjqAAwEOQS9BdWRpby8wMS5tcDMwAQADD9acwP3B9JCKvOWgeITsQs8Bnkcgl5PzmdXcrBmWYldvmq+D01acK0PPFJLBFt87WTPO9kTTn73YcjvBFn+mIQq1/eikISqdWvaAi3cdd1ZRAwUEAA==")), false, "password");
    }

    @Test public void compressedSolidRarKeepsNineTracksAndBonusFolders() throws Exception {
        // RAR 7.30 -m4 -md1m -s. Synthetic silent MPEG frames, one pixel,
        // plain text, desktop.ini, icon and four explicit directory entries.
        String fixture = "eNoLSixSlGJnZDgW9eACDyMrBws7I2MDEDD0uq6SNmdiusXAcouhoZnp06TuSQ0yjKqOOUmlufpBXgaG5qYmhhaGuq5F+WH5mcmpeqXF+p7J+Xl6mcn5h8+Fq7K4OH0LMDnrynL04lTBZuXkCrtli55YKdkw/rh74MD5lhjntOTkisnSxyLjhJqZcg/u+JCemnZhN/durp22B9Z3/dIvzJrU1NT1ozO6UudkkvTBaplpG/bPErhru8/MiompFclVB2QYNfC6KiW1OLskv0AvMy/TXZ5plWL9+9ov1kxMfQwsa7WAZrzfH7YMaIYmXjMcS1My8/UNDPVyC4wdBLl/vl+z5N9V/i8NrQwrVPvfAE3rYGA5pws0TfLv/lBiTTMCmybPKv+S8RmDYcPTORBz3hsAzUnYXe9NrDnGIHMc5YDmMEk76E80sYOYM8EEaM5f5pXlxJpjgjCnuWGDXRgTxJyN5iBzPBdkEmuOKcKc1wekXXtVIOZcsgKaE/P53VdizTGDm8McwpDgeHySLdCcBgaWz3tBce+10UqCWJPMESbtcahz5P4BNWnKQZBJs2ousxNrkgXIJGcZoEkajAof8qNVoCZtPQIyqU726RliTbIEmeQqBTKJ6Yx4kRqfDRPTZgYWsDnGxlyFQHO08JrjlJ8HJBOLSvQK8tJd9Q1eLvK5MJ3Rw8mp5uPLuge/y97st/1wd8PfGJvCrPnHXtbGLW9doXC0/pS8If80j98p189YHdpY5MjE1I6al/Tx5/C8tPyi3MSSTGBGLzPVK6kocZBjWbl/bsOqXxvrgYZNY2D5Iwg0TF6J5TNBwyAeKE5OzUssyswHGebELdxxJ2jvqxmnvDUPB6T7Wm+ctl3mQNT/I2/1mJgYGBkONDMeYGBUIhy8W7cpZhGvBeyQaQePWGkgaZHBp+XwPilPQSTFrGDFsuVhgcysLAwAnFrRzw==";
        byte[] rar = new InflaterInputStream(new ByteArrayInputStream(Base64.getDecoder().decode(fixture))).readAllBytes();
        Map<String,String> files = extract(rar, "rar", false);
        String root = "Album/RJ01754181-EroVoice.us/";
        assertEquals(12, files.size());
        for (int i = 1; i <= 9; i++) assertTrue(files.containsValue(root + "Audio/0" + i + ".mp3"));
        assertTrue(files.containsValue(root + "Bonus/art.png"));
        assertTrue(files.containsValue(root + "Bonus/scenario.txt"));
        assertTrue(files.containsValue(root + "Information.v5.txt"));
        assertEquals("dictionary", AudioArchive.reason(new IOException("Declared dictionary size is not supported.")));
        assertEquals("compression", AudioArchive.reason(new IOException("Unsupported compression method for RAR file.")));
    }

    @Test public void recoveryRecordDoesNotInvalidateCompleteAudioOrHideBrokenHeaders() throws Exception {
        // RAR 7.30 -m3 -qo+ -rr1p. libarchive 3.8.1 returns ARCHIVE_FATAL
        // after the MP3, while parsing RR. The original passes `rar t`.
        String fixture = "eNoLSixSlGJnZPiUO/0fPyMrNwcXI/OnhgaGs40NDLcWZV+0ZmKax8CyVquhmen9/rBlDcyMmo45SaW5+kFeBobmpiaGFoa6rkX5YfmZyal6pcX6jqUpmfn6BoZ6uQXGh5ukjZj+GGXzNK7fY22YxjQhyE3ASK9aStnk/62IBW8rbwTzMbOdYGAAogYGRqZAf239Y+3ODHEOlFrsKLKGUYiZnXkZEwMQgcwOCmJiZ6wOcqqNZrmnJnx67VQ1RgaGAAYGBkYgDQFXoRgErkFpNagsIwOIYXp+RujLL5H7Fdb+tjTavIMnaDiGHYNseVggMysLAwBAw6J1";
        byte[] rar = new InflaterInputStream(new ByteArrayInputStream(Base64.getDecoder().decode(fixture))).readAllBytes();
        assertTrue(extract(rar, "rar", false).containsValue("Album/RJ01754181-EroVoice.us/Audio/01.mp3"));
        for (int offset : new int[]{28, 122, 213, 530}) { // file, QO, RR, end header CRC
            byte[] broken = rar.clone();
            broken[offset] ^= 1;
            reject(zip("broken.rar", broken), false, "crc");
        }
        reject(zip("incomplete.rar", java.util.Arrays.copyOf(rar, 529)), false, "truncated");
    }

    @Test public void selectedTreeReadsNestedAudioWithOpaqueIdsAndNoWriteAccess() throws Exception {
        File root = InstrumentationRegistry.getInstrumentation().getTargetContext().getCacheDir();
        File temp = Files.createTempDirectory(root.toPath(), "picked").toFile();
        File source = new File(temp, "original");
        byte[] mp3 = new byte[13 * 417];
        for (int i = 0; i < mp3.length; i += 417) {
            System.arraycopy(new byte[]{-1, -5, -112, 100}, 0, mp3, i, 4);
        }
        Files.write(source.toPath(), mp3);
        Uri tree = DocumentsContract.buildTreeDocumentUri("fixture.test", "root:id");
        ContentResolver resolver = ContentResolver.wrap(new ContentProvider() {
            @Override public boolean onCreate() { return true; }
            @Override public String getType(Uri uri) { return null; }
            @Override public Uri insert(Uri uri, ContentValues values) { throw new AssertionError(); }
            @Override public int delete(Uri uri, String where, String[] args) { throw new AssertionError(); }
            @Override public int update(Uri uri, ContentValues v, String where, String[] args) { throw new AssertionError(); }
            @Override public Cursor query(Uri uri, String[] columns, String where, String[] args, String order) {
                MatrixCursor rows = new MatrixCursor(columns);
                if (columns.length == 1) rows.addRow(new Object[]{"作品"});
                else if ("root:id".equals(DocumentsContract.getDocumentId(uri))) {
                    rows.addRow(new Object[]{"x/y", "Audio", DocumentsContract.Document.MIME_TYPE_DIR});
                    rows.addRow(new Object[]{"other", "desktop.ini", "text/plain"});
                } else {
                    assertEquals("x/y", DocumentsContract.getDocumentId(uri));
                    rows.addRow(new Object[]{"file", "01.mp3", "audio/mpeg"});
                }
                return rows;
            }
            @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
                assertEquals("file", DocumentsContract.getDocumentId(uri));
                assertEquals("r", mode);
                return ParcelFileDescriptor.open(source, ParcelFileDescriptor.MODE_READ_ONLY);
            }
        });
        try {
            File full = new File(temp.getPath()) {
                @Override public long getUsableSpace() { return 1; }
            };
            try {
                new AudioArchive(full, () -> false, n -> {}).importFolder(resolver, tree);
                fail("No space left for staging");
            } catch (IOException e) {
                assertEquals("space", AudioArchive.reason(e));
            }
            Map<String, String> files = new AudioArchive(temp, () -> false, n -> {}).importFolder(resolver, tree);
            assertEquals(1, files.size());
            assertTrue(files.containsValue("作品/Audio/01.mp3"));
            assertArrayEquals(mp3, Files.readAllBytes(new File(temp, files.keySet().iterator().next()).toPath()));
            assertArrayEquals(mp3, Files.readAllBytes(source.toPath()));
        } finally {
            for (File file : temp.listFiles()) file.delete();
            temp.delete();
        }
    }

    private static void reject(byte[] bytes, boolean cancel, String reason) {
        try {
            extract(bytes, "zip", cancel);
            fail("Archive should not be published");
        } catch (IOException e) {
            if (reason != null) assertEquals(reason, AudioArchive.reason(e));
        }
    }

    @Test public void unsafeOrInvalidMembersNeverSucceed() throws Exception {
        reject(zip("../outside.wav", new byte[32]), false, "unsafe");
        reject(zip("fake.mp3", new byte[100]), false, null);
        reject(new byte[80], false, null);
        // Synthetic Unix symlink, then a ZIP member with its encrypted flag set.
        reject(Base64.getDecoder().decode("UEsDBBQAAAAAAAAAIQCjZRntCQAAAAkAAAAEAAAAbGluay4uL2VzY2FwZVBLAQIUAxQAAAAAAAAAIQCjZRntCQAAAAkAAAAEAAAAAAAAAAAAAAD/oQAAAABsaW5rUEsFBgAAAAABAAEAMgAAACsAAAAAAA=="), false, "unsafe");
        reject(Base64.getDecoder().decode("UEsDBBQAAQAAAAAAIQCjZRntCQAAAAkAAAANAAAAZW5jcnlwdGVkLndhdi4uL2VzY2FwZVBLAQIUAxQAAQAAAAAAIQCjZRntCQAAAAkAAAANAAAAAAAAAAAAAACkgQAAAABlbmNyeXB0ZWQud2F2UEsFBgAAAAABAAEAOwAAADQAAAAAAA=="), false, "password");
    }
}
