package com.meteor.kikoeruflutter;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.os.Build;

import com.wireguard.android.backend.GoBackend;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** Start the library's service in the foreground before calling GoBackend.UP. */
public final class IraukanVpnService extends GoBackend.VpnService {
    private static final String CHANNEL = "ira_vpn";
    private static volatile CompletableFuture<IraukanVpnService> ready;
    private static volatile IraukanVpnService active;
    static IraukanVpnService current() { return active; }
    private final CountDownLatch destroyed = new CountDownLatch(1);
    private Notification.Builder notification;

    private Notification status(boolean connected) {
        boolean id = "id".equals(getResources().getConfiguration().getLocales().get(0).getLanguage());
        return notification.setContentText(connected ? (id ? "Tersambung" : "Connected")
                : (id ? "Menyambung…" : "Connecting…")).build();
    }

    void verified() {
        if (active == this) startForeground(8642, status(true));
    }

    static void start(android.content.Context app) throws Exception {
        ready = new CompletableFuture<>();
        Intent intent = new Intent(app, IraukanVpnService.class);
        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent);
        else app.startService(intent);
        ready.get(5, TimeUnit.SECONDS);
    }

    static void shutdown(android.content.Context app) throws Exception {
        CompletableFuture<IraukanVpnService> started = ready;
        if (started == null) return;
        app.stopService(new Intent(app, IraukanVpnService.class));
        if (!started.isCompletedExceptionally() && started.isDone()
                && !started.get().destroyed.await(5, TimeUnit.SECONDS))
            throw new VpnProfile.Invalid("service");
        ready = null;
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        CompletableFuture<IraukanVpnService> pending = ready;
        if (pending == null || intent == null) {
            stopSelf();
            return START_NOT_STICKY;
        }
        try {
            super.onStartCommand(intent, flags, startId);
            Notification.Builder builder;
            if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager.class).createNotificationChannel(
                        new NotificationChannel(CHANNEL, "VPN Iraukan", NotificationManager.IMPORTANCE_LOW));
                builder = new Notification.Builder(this, CHANNEL);
            } else builder = new Notification.Builder(this);
            Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
            notification = builder.setSmallIcon(android.R.drawable.ic_lock_lock)
                    .setContentTitle("VPN Iraukan · WireGuard")
                    .setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE))
                    .setOnlyAlertOnce(true).setOngoing(true);
            startForeground(8642, status(false));
            active = this;
            pending.complete(this);
        } catch (RuntimeException e) {
            pending.completeExceptionally(new VpnProfile.Invalid("service"));
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    @Override public void onRevoke() {
        if (active == this) active = null;
        VpnRuntime.get(this).revoked(this);
        super.onRevoke();
    }

    @Override public void onDestroy() {
        if (active == this) active = null;
        try { super.onDestroy(); }
        finally { destroyed.countDown(); }
    }
}
