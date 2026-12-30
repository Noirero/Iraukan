package com.meteor.kikoeruflutter;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.net.VpnService;
import android.os.Binder;
import android.os.Build;
import android.os.ParcelFileDescriptor;

/** In the instrumentation APK's own UID, not the app process. No VPN peer,
 * forwarding or recording: hand a disposable TUN back to the test. */
public final class RouteFixture extends ContentProvider {
    static final String TARGET = "com.noirero.hiraukan.beta";

    public static final class ExternalVpn extends VpnService {
        ParcelFileDescriptor establish(Context context) throws Exception {
            attachBaseContext(context);
            return tunnel(new Builder(), "192.0.2.2");
        }
    }

    static ParcelFileDescriptor tunnel(VpnService.Builder builder, String address) throws Exception {
        return builder.addAddress(address, 32).addRoute("0.0.0.0", 0)
                .addDnsServer("192.0.2.53").addAllowedApplication(TARGET).establish();
    }

    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) {
        if (!TARGET.equals(getCallingPackage()) || !"r".equals(mode)
                || !Build.HARDWARE.equals("ranchu")) throw new SecurityException();
        long token = Binder.clearCallingIdentity();
        try {
            Context app = getContext();
            if (VpnService.prepare(app) != null) throw new IllegalStateException("Test VPN not prepared");
            return new ExternalVpn().establish(app);
        } catch (Exception e) {
            throw new IllegalStateException(e);
        } finally {
            Binder.restoreCallingIdentity(token);
        }
    }

    @Override public boolean onCreate() { return true; }
    @Override public Cursor query(Uri u, String[] p, String s, String[] a, String o) { return null; }
    @Override public String getType(Uri u) { return null; }
    @Override public Uri insert(Uri u, ContentValues v) { throw new UnsupportedOperationException(); }
    @Override public int delete(Uri u, String s, String[] a) { throw new UnsupportedOperationException(); }
    @Override public int update(Uri u, ContentValues v, String s, String[] a) { throw new UnsupportedOperationException(); }
}
