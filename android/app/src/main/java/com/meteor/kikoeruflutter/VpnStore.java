package com.meteor.kikoeruflutter;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;

import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.security.KeyStore;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Accessed only on the VPN worker. Neither Android backup nor portable
 * backup includes noBackupFilesDir. The intent marker survives key loss. */
final class VpnStore {
    private static final String ALIAS = "ira.wireguard.v1";
    private final AtomicFile file;
    private final File required;
    private final String packageId;

    VpnStore(Context context) {
        packageId = context.getPackageName();
        file = new AtomicFile(new File(context.getNoBackupFilesDir(), "wireguard.bin"));
        required = new File(context.getNoBackupFilesDir(), "vpn-required");
    }

    boolean required() { return required.exists(); }

    void require(boolean value) throws Exception {
        if (value) required.createNewFile();
        else if (required() && !required.delete()) throw new VpnProfile.Invalid("storage");
        if (required() != value) throw new VpnProfile.Invalid("storage");
    }

    private SecretKey key(boolean create) throws Exception {
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        SecretKey key = (SecretKey) store.getKey(ALIAS, null);
        if (key != null || !create) return key;
        KeyGenerator generator = KeyGenerator.getInstance("AES", "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build());
        return generator.generateKey();
    }

    private JSONObject read() throws Exception {
        if (!file.getBaseFile().exists() && !new File(file.getBaseFile() + ".bak").exists())
            return new JSONObject().put("profiles", new JSONObject()).put("selected", "");
        byte[] bytes = file.readFully();
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key(false), new GCMParameterSpec(128, bytes, 0, 12));
        byte[] plain = cipher.doFinal(bytes, 12, bytes.length - 12);
        try {
            return new JSONObject(new String(plain, java.nio.charset.StandardCharsets.UTF_8));
        } finally {
            Arrays.fill(plain, (byte) 0);
        }
    }

    private void save(JSONObject data) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, key(true));
        byte[] iv = cipher.getIV();
        if (iv.length != 12) throw new VpnProfile.Invalid("storage");
        byte[] bytes = cipher.doFinal(data.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));
        FileOutputStream stream = file.startWrite();
        try {
            stream.write(iv);
            stream.write(bytes);
            file.finishWrite(stream);
        } catch (Exception e) {
            file.failWrite(stream);
            throw e;
        }
    }

    void edit(String action, String id, String name, String text) throws Exception {
        JSONObject data = read();
        JSONObject profiles = data.getJSONObject("profiles");
        String selected = data.getString("selected");
        if (text != null) {
            VpnProfile.parse(text, packageId);
            id = UUID.randomUUID().toString();
            profiles.put(id, new JSONObject().put("name", VpnProfile.label(name)).put("config", text));
            if (selected.isEmpty()) data.put("selected", id);
        } else {
            if (!profiles.has(id)) throw new VpnProfile.Invalid("missing");
            switch (action) {
                case "rename": profiles.getJSONObject(id).put("name", VpnProfile.label(name)); break;
                case "select": case "connect":
                    if ("select".equals(action) && required()) throw new VpnProfile.Invalid("active");
                    data.put("selected", id);
                    break;
                case "delete":
                    if (selected.equals(id) && required()) throw new VpnProfile.Invalid("active");
                    profiles.remove(id);
                    if (selected.equals(id)) data.put("selected", profiles.length() > 0 ? profiles.keys().next() : "");
                    break;
                default: throw new VpnProfile.Invalid("format");
            }
        }
        save(data);
    }

    com.wireguard.config.Config selected() throws Exception {
        JSONObject data = read();
        return VpnProfile.parse(data.getJSONObject("profiles").getJSONObject(data.getString("selected"))
                .getString("config"), packageId);
    }

    void describe(Map<String, Object> state) throws Exception {
        JSONObject data = read();
        JSONObject profiles = data.getJSONObject("profiles");
        Map<String, String> labels = new LinkedHashMap<>();
        for (java.util.Iterator<String> it = profiles.keys(); it.hasNext();) {
            String id = it.next();
            labels.put(id, profiles.getJSONObject(id).getString("name"));
        }
        state.put("profiles", labels);
        state.put("selected", data.getString("selected"));
    }
}
