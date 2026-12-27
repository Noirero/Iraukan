package com.meteor.kikoeruflutter;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import android.os.Handler;
import android.os.Looper;

import java.io.File;
import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;

/** Flutter only. There is no JavaScript interface to these operations. */
public final class DownloadTools {
    private static final AtomicBoolean busy = new AtomicBoolean();
    private static volatile boolean cancelled;

    private static final int PICK_FOLDER = 0x4556;
    private static final int EXPORT_AUDIO = 0x4557;
    private MethodChannel.Result exportResult;
    private File exportFile;
    private final MethodChannel channel;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Context app;
    private final MigrationDocument migration;
    private Activity activity;
    private MethodChannel.Result folderResult;
    private File folderTemp;

    public static DownloadTools register(Context context, BinaryMessenger messenger) {
        return new DownloadTools(context, messenger);
    }

    private DownloadTools(Context context, BinaryMessenger messenger) {
        app = context.getApplicationContext();
        migration = new MigrationDocument(app.getContentResolver());
        if (context instanceof Activity) activity = (Activity) context;
        HlsDownloadService.actions = new MethodChannel(messenger, "hiraukan/hls");
        channel = new MethodChannel(messenger, "hiraukan/download-tools");
        channel.setMethodCallHandler((call, result) -> {
            try {
                if (call.method.equals("migrationPick")) {
                    migration.pick(activity, Boolean.TRUE.equals(call.arguments), result);
                    return;
                }
                if (call.method.startsWith("migration")) {
                    migration.run(call, result);
                    return;
                }
                switch (call.method) {
                    case "hlsWifi":
                        ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
                        NetworkCapabilities caps = cm.getNetworkCapabilities(cm.getActiveNetwork());
                        result.success(caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                                && !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR));
                        break;
                    case "hlsProgress":
                        HlsDownloadService.progress(app, call.argument("id"), call.argument("percent"),
                                call.argument("indonesian"), call.argument("progress"));
                        result.success(null);
                        break;
                    case "hlsStop":
                        HlsDownloadService.stop(app, (String) call.arguments);
                        result.success(null);
                        break;
                    case "hlsDecrypt":
                        new Thread(() -> {
                            try {
                                byte[] key = call.argument("key");
                                byte[] iv = call.argument("iv");
                                byte[] bytes = call.argument("bytes");
                                Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
                                cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
                                byte[] data = cipher.doFinal(bytes);
                                main.post(() -> result.success(data));
                            } catch (Exception e) {
                                main.post(() -> result.error("encryption", null, null));
                            }
                        }).start();
                        break;
                    case "exportAudio":
                        if (activity == null || exportResult != null) {
                            result.error("busy", null, null);
                            break;
                        }
                        exportFile = new File((String) call.arguments);
                        activity.startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                                .addCategory(Intent.CATEGORY_OPENABLE).setType("audio/mp4")
                                .putExtra(Intent.EXTRA_TITLE, exportFile.getName()), EXPORT_AUDIO);
                        exportResult = result;
                        break;
                    case "port":
                        result.success(DownloadNetwork.port(app));
                        break;
                    case "space":
                        result.success(new File((String) call.arguments).getUsableSpace());
                        break;
                    case "scriptsDirectory":
                        result.success(app.getNoBackupFilesDir().getAbsolutePath());
                        break;
                    case "cancel":
                        cancelled = true;
                        result.success(null);
                        break;
                    case "pickFolder":
                        if (activity == null || activity.isFinishing()) {
                            result.error("folder", null, null);
                            break;
                        }
                        if (folderResult != null || busy.get()) {
                            result.error("busy", null, null);
                            break;
                        }
                        folderTemp = new File((String) call.argument("temp"));
                        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_PREFIX_URI_PERMISSION);
                        activity.startActivityForResult(intent, PICK_FOLDER);
                        folderResult = result;
                        break;
                    case "extract":
                        File source = new File((String) call.argument("source"));
                        File temp = new File((String) call.argument("temp"));
                        stage(source, null, temp, result);
                        break;
                    default:
                        result.notImplemented();
                }
            } catch (IOException | RuntimeException e) {
                result.error(call.method.equals("pickFolder") ? "folder" : "route", null, null);
            }
        });
    }

    public boolean handleActivityResult(int code, int status, Intent data) {
        if (migration.handle(code, status, data)) return true;
        if (code == EXPORT_AUDIO) {
            MethodChannel.Result pending = exportResult;
            exportResult = null;
            File file = exportFile;
            if (pending == null) return true;
            Uri uri = data == null ? null : data.getData();
            if (status != Activity.RESULT_OK) pending.success(null);
            else if (uri == null || !"content".equals(uri.getScheme()) ||
                    !android.provider.DocumentsContract.isDocumentUri(app, uri)) pending.success(false);
            else new Thread(() -> {
                try (java.io.InputStream in = new java.io.FileInputStream(file);
                     java.io.OutputStream out = app.getContentResolver().openOutputStream(uri, "wt")) {
                    byte[] buffer = new byte[65536];
                    int n;
                    while ((n = in.read(buffer)) != -1) out.write(buffer, 0, n);
                } catch (Exception e) {
                    main.post(() -> pending.success(false));
                    return;
                }
                main.post(() -> pending.success(true));
            }).start();
            return true;
        }
        if (code != PICK_FOLDER) return false;
        MethodChannel.Result result = folderResult;
        folderResult = null;
        if (result == null) return true;
        Uri tree = data == null ? null : data.getData();
        if (status != Activity.RESULT_OK || tree == null) result.success(null);
        else if (!"content".equals(tree.getScheme())) result.error("folder", null, null);
        else stage(null, tree, folderTemp, result);
        folderTemp = null;
        return true;
    }

    public void detachActivity() {
        migration.detach();
        // AudioService keeps the engine alive. Background transfers still
        // need network, free-space checks and extraction without a screen.
        activity = null;
        if (exportResult != null) exportResult.success(null);
        exportResult = null;
        if (folderResult != null) folderResult.success(null);
        folderResult = null;
        folderTemp = null;
    }

    private void stage(File source, Uri tree, File temp, MethodChannel.Result result) {
        if (!busy.compareAndSet(false, true)) {
            result.error("busy", null, null);
            return;
        }
        cancelled = false;
        new Thread(() -> {
            try {
                AudioArchive archive = new AudioArchive(temp, () -> cancelled,
                        bytes -> main.post(() -> channel.invokeMethod("progress", bytes)));
                Object files = tree == null ? archive.extract(source) : archive.importFolder(app.getContentResolver(), tree);
                main.post(() -> result.success(files));
            } catch (IOException | RuntimeException | LinkageError e) {
                String reason = AudioArchive.reason(e);
                main.post(() -> result.error(tree != null && reason.equals("invalid") ? "folder" : reason, null, null));
            } finally {
                busy.set(false);
            }
        }, "audio-unpack").start();
    }
}
