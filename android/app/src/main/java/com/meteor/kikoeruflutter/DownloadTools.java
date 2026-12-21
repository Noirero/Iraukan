package com.meteor.kikoeruflutter;

import android.content.Context;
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

    public static void register(Context context, BinaryMessenger messenger) {
        MethodChannel channel = new MethodChannel(messenger, "hiraukan/download-tools");
        Handler main = new Handler(Looper.getMainLooper());
        channel.setMethodCallHandler((call, result) -> {
            try {
                switch (call.method) {
                    case "port":
                        result.success(DownloadNetwork.port(context));
                        break;
                    case "space":
                        result.success(new File((String) call.arguments).getUsableSpace());
                        break;
                    case "scriptsDirectory":
                        result.success(context.getNoBackupFilesDir().getAbsolutePath());
                        break;
                    case "cancel":
                        cancelled = true;
                        result.success(null);
                        break;
                    case "extract":
                        File source = new File((String) call.argument("source"));
                        File temp = new File((String) call.argument("temp"));
                        if (!busy.compareAndSet(false, true)) {
                            result.error("busy", null, null);
                            break;
                        }
                        cancelled = false;
                        new Thread(() -> {
                            try {
                                AudioArchive archive = new AudioArchive(temp, () -> cancelled,
                                        bytes -> main.post(() -> channel.invokeMethod("progress", bytes)));
                                Object files = archive.extract(source);
                                main.post(() -> result.success(files));
                            } catch (IOException | RuntimeException | LinkageError e) {
                                String reason = AudioArchive.reason(e);
                                main.post(() -> result.error(reason, null, null));
                            } finally {
                                busy.set(false);
                            }
                        }, "audio-unpack").start();
                        break;
                    default:
                        result.notImplemented();
                }
            } catch (IOException | RuntimeException e) {
                result.error("route", null, null);
            }
        });
    }
}
