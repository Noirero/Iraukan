package com.meteor.kikoeruflutter;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Build;

import com.wireguard.android.backend.GoBackend;

import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** Start the library's service in the foreground before calling GoBackend.UP. */
public final class IraukanVpnService extends GoBackend.VpnService {
    private static final String CHANNEL = "ira_vpn";
    static final String OPEN = "com.noirero.hiraukan.OPEN_VPN";
    private static final int ID = 8642;
    private static volatile String language = "id";
    private static volatile CompletableFuture<IraukanVpnService> ready;
    private static volatile IraukanVpnService active;
    static IraukanVpnService current() { return active; }
    private final CountDownLatch destroyed = new CountDownLatch(1);
    private final String session = UUID.randomUUID().toString();
    private PendingIntent open, turnOff;
    private boolean connected;
    volatile boolean stopping;

    static void setLanguage(String value) {
        language = value;
        IraukanVpnService service = active;
        if (service != null) service.showStatus();
    }

    private synchronized void showStatus() {
        if (active != this || stopping) return;
        String locale = language;
        if (locale == null) locale = getResources().getConfiguration().getLocales().get(0).getLanguage();
        boolean id = "id".equals(locale) || "in".equals(locale);
        Notification.Builder builder = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(this, CHANNEL) : new Notification.Builder(this);
        if (Build.VERSION.SDK_INT >= 31)
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        startForeground(ID, builder.setSmallIcon(android.R.drawable.ic_lock_lock)
                .setContentTitle("VPN Iraukan · WireGuard")
                .setContentText(connected ? (id ? "Tersambung" : "Connected")
                        : (id ? "Menyambung…" : "Connecting…"))
                .setContentIntent(open)
                .addAction(new Notification.Action.Builder(null, id ? "Matikan VPN" : "Turn off VPN", turnOff).build())
                .setOnlyAlertOnce(true).setOngoing(true).build());
    }

    synchronized void verified() {
        connected = true;
        showStatus();
    }

    // The private receiver also works without an Activity or a Flutter engine.
    public static final class TurnOff extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            IraukanVpnService service = active;
            if (service != null) {
                if (service.stopping || !service.session.equals(intent.getAction())) return;
                service.stopping = true;
            }
            PendingResult pending = goAsync();
            VpnRuntime.get(context).externalOff(service, pending::finish);
        }
    }

    static void start(Context app) throws Exception {
        ready = new CompletableFuture<>();
        Intent intent = new Intent(app, IraukanVpnService.class);
        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent);
        else app.startService(intent);
        ready.get(5, TimeUnit.SECONDS);
    }

    static void shutdown(Context app) throws Exception {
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
            if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager.class).createNotificationChannel(
                        new NotificationChannel(CHANNEL, "VPN Iraukan", NotificationManager.IMPORTANCE_LOW));
            }
            Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName())
                    .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(OPEN, true);
            open = PendingIntent.getActivity(this, ID, launch, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
            turnOff = PendingIntent.getBroadcast(this, ID, new Intent(this, TurnOff.class).setAction(session),
                    PendingIntent.FLAG_IMMUTABLE);
            active = this;
            showStatus();
            pending.complete(this);
        } catch (RuntimeException e) {
            pending.completeExceptionally(new VpnProfile.Invalid("service"));
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    @Override public void onRevoke() {
        if (active == this) active = null;
        VpnRuntime.get(this).externalOff(this, null);
        super.onRevoke();
    }

    @Override public void onDestroy() {
        if (active == this) active = null;
        if (turnOff != null) turnOff.cancel();
        stopForeground(STOP_FOREGROUND_REMOVE);
        try { super.onDestroy(); }
        finally { destroyed.countDown(); }
    }
}
