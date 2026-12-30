package com.meteor.kikoeruflutter;

import android.app.*;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import io.flutter.plugin.common.MethodChannel;

/** Keeps the existing app process and its VPN-bound Dart worker alive. */
public final class HlsDownloadService extends Service {
    private static final String CHANNEL = "hiraukan_hls";
    private static final int ID = 7471;
    static MethodChannel actions;
    private static String job;
    private PowerManager.WakeLock lock;

    static void progress(Context app, String id, int percent, boolean indonesian, String progress) {
        Intent intent = new Intent(app, HlsDownloadService.class)
                .putExtra("progress", progress)
                .putExtra("job", id).putExtra("percent", percent).putExtra("id", indonesian);
        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent);
        else app.startService(intent);
        job = id;
    }

    static void stop(Context app, String id) {
        if (!id.equals(job)) return;
        job = null;
        app.stopService(new Intent(app, HlsDownloadService.class));
    }

    private PendingIntent control(String action) {
        Intent i = new Intent(this, HlsDownloadService.class).setAction(action).putExtra("job", job);
        return PendingIntent.getService(this, job.hashCode(), i,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (job == null || intent == null || !job.equals(intent.getStringExtra("job"))) {
            if (job == null) stopSelf();
            return START_NOT_STICKY;
        }
        String action = intent.getAction();
        if ("pause".equals(action) || "cancel".equals(action)) {
            if (actions != null) actions.invokeMethod(action, job);
            return START_NOT_STICKY;
        }
        boolean id = intent.getBooleanExtra("id", false);
        int percent = intent.getIntExtra("percent", 0);
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager.class).createNotificationChannel(
                    new NotificationChannel(CHANNEL, "Hiraukan · HLS", NotificationManager.IMPORTANCE_LOW));
            builder = new Notification.Builder(this, CHANNEL);
        } else builder = new Notification.Builder(this);
        String progress = intent.getStringExtra("progress");
        Notification n = builder.setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(id ? "Mengunduh audio · Hiraukan" : "Downloading audio · Hiraukan")
                .setContentText(progress).setStyle(new Notification.BigTextStyle().bigText(progress))
                .setOnlyAlertOnce(true).setOngoing(true).setProgress(100, percent, false)
                .addAction(android.R.drawable.ic_media_pause, id ? "Jeda" : "Pause", control("pause"))
                .addAction(android.R.drawable.ic_delete, id ? "Batal" : "Cancel", control("cancel")).build();
        try {
            startForeground(ID, n);
            if (lock == null) lock = getSystemService(PowerManager.class)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Hiraukan:Hls");
            if (!lock.isHeld()) lock.acquire(60 * 60 * 1000L);
        } catch (RuntimeException e) {
            if (actions != null) actions.invokeMethod("pause", job);
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    @Override public void onTimeout(int startId, int type) {
        if (actions != null && job != null) actions.invokeMethod("pause", job);
        stopSelf();
    }

    @Override public void onDestroy() {
        if (lock != null && lock.isHeld()) lock.release();
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent intent) { return null; }
}
