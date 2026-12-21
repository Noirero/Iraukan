package com.meteor.kikoeruflutter;

import static org.junit.Assert.*;

import androidx.test.platform.app.InstrumentationRegistry;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.util.Base64;
import java.util.Map;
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
        reject(zip("corrupt.rar", rar5), false, null);
        byte[] nested = zip("folder/disc.zip", zip("disc/album.rar", rar));
        assertTrue(extract(nested, "zip", false).containsValue("a.wav"));
        rar[10] |= 1;
        reject(zip("part1.rar", rar), false, "volume");
        reject(nested, true, "cancelled");
        reject(zip("more.zip", zip("more.zip", nested)), false, "limit");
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
