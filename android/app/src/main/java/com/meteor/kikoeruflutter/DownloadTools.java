package com.meteor.kikoeruflutter;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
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
    private final MethodChannel channel;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Context app;
    private Activity activity;
    private MethodChannel.Result folderResult;
    private File folderTemp;

    public static DownloadTools register(Context context, BinaryMessenger messenger) {
        return new DownloadTools(context, messenger);
    }

    private DownloadTools(Context context, BinaryMessenger messenger) {
        app = context.getApplicationContext();
        if (context instanceof Activity) activity = (Activity) context;
        channel = new MethodChannel(messenger, "hiraukan/download-tools");
        channel.setMethodCallHandler((call, result) -> {
            try {
                switch (call.method) {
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
        // AudioService keeps the engine alive. Background transfers still
        // need network, free-space checks and extraction without a screen.
        activity = null;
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
