package com.meteor.kikoeruflutter;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.net.Uri;
import android.net.VpnService;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.function.Consumer;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Files and clipboard data stay native. Flutter receives labels and status only. */
public final class VpnBridge {
    private static final int PERMISSION = 8411, DOCUMENT = 8412;
    private static final String CHANNEL = "com.meteor.kikoeruflutter/vpn";
    private final Activity activity;
    private final VpnRuntime vpn;
    private final MethodChannel channel;
    private final Consumer<Map<String, Object>> listener;
    private MethodChannel.Result pending;
    private int pendingCode;
    private String pendingName;
    private boolean detached;

    public VpnBridge(Activity activity, BinaryMessenger messenger) {
        this.activity = activity;
        vpn = VpnRuntime.get(activity);
        channel = new MethodChannel(messenger, CHANNEL);
        // AudioService can keep Dart playback alive after Activity disposal.
        // Keep sending route changes without retaining the Activity or engine.
        WeakReference<BinaryMessenger> engine = new WeakReference<>(messenger);
        listener = state -> {
            BinaryMessenger active = engine.get();
            if (active != null) new MethodChannel(active, CHANNEL).invokeMethod("changed", state);
        };
        vpn.listener = listener;
        channel.setMethodCallHandler(this::handle);
    }

    public void dispose() {
        detached = true;
        if (vpn.listener == listener) {
            channel.setMethodCallHandler(null);
        }
        if (pending != null) pending.error("interrupted", null, null);
        pending = null;
    }

    private interface Operation { void run() throws Exception; }

    private void submit(MethodChannel.Result result, Operation operation) {
        vpn.worker.execute(() -> {
            try {
                operation.run();
                Map<String, Object> state = vpn.snapshot();
                vpn.main.post(() -> result.success(state));
            } catch (Exception | LinkageError e) {
                String code = e instanceof VpnProfile.Invalid ? e.getMessage() : "storage";
                vpn.main.post(() -> result.error(code, null, null));
            }
        });
    }

    private void handle(MethodCall call, MethodChannel.Result result) {
        if ("notificationLocale".equals(call.method)) {
            IraukanVpnService.setLanguage(call.argument("language"));
            result.success(null);
            return;
        }
        String id = call.argument("id");
        String name = call.argument("name");
        if (pending != null && !"status".equals(call.method)) {
            result.error("busy", null, null);
            return;
        }
        try {
            switch (call.method) {
                case "status": submit(result, () -> {}); break;
                case "require": submit(result, () -> vpn.store.require(true)); break;
                case "check": submit(result, vpn::check); break;
                case "off": submit(result, vpn::off); break;
                case "connect":
                    pending = result;
                    pendingCode = PERMISSION;
                    vpn.worker.execute(() -> {
                        try {
                            vpn.arm(id);
                            vpn.main.post(this::requestPermission);
                        } catch (Exception | LinkageError e) {
                            vpn.main.post(() -> finishError("storage"));
                        }
                    });
                    break;
                case "file":
                    pending = result;
                    pendingCode = DOCUMENT;
                    pendingName = name;
                    activity.startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), DOCUMENT);
                    break;
                case "paste":
                    ClipData clip = activity.getSystemService(ClipboardManager.class).getPrimaryClip();
                    CharSequence text = clip == null ? null : clip.getItemAt(0).getText();
                    if (text == null) result.error("clipboard", null, null);
                    else submit(result, () -> vpn.store.edit("paste", null, name, text.toString()));
                    break;
                case "delete": case "rename": case "select":
                    submit(result, () -> vpn.store.edit(call.method, id, name, null));
                    break;
                default: result.notImplemented();
            }
        } catch (RuntimeException e) {
            pending = null;
            result.error("import", null, null);
        }
    }

    private void finishError(String code) {
        if (pending != null) pending.error(code, null, null);
        pending = null;
    }

    private void requestPermission() {
        if (detached || pending == null) return;
        try {
            Intent intent = VpnService.prepare(activity);
            if (intent != null) activity.startActivityForResult(intent, PERMISSION);
            else handleActivityResult(PERMISSION, Activity.RESULT_OK, null);
        } catch (RuntimeException e) {
            finishError("permission");
        }
    }

    public boolean handleActivityResult(int code, int outcome, Intent data) {
        if (code != PERMISSION && code != DOCUMENT) return false;
        if (code != pendingCode) return true;
        MethodChannel.Result result = pending;
        pending = null;
        if (result == null) return true;
        if (code == PERMISSION) {
            if (outcome == Activity.RESULT_OK) submit(result, vpn::connect);
            else submit(result, () -> {}); // VPN intent is already persistent
        } else if (outcome == Activity.RESULT_OK && data != null && data.getData() != null) {
            String label = pendingName;
            Uri uri = data.getData();
            submit(result, () -> vpn.store.edit("file", null, label, readDocument(uri)));
        } else submit(result, () -> {});
        return true;
    }

    private String readDocument(Uri uri) throws VpnProfile.Invalid {
        if (!"content".equals(uri.getScheme())) throw new VpnProfile.Invalid("import");
        try (InputStream in = activity.getContentResolver().openInputStream(uri)) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[4096];
            int read;
            while ((read = in.read(buffer)) != -1) {
                if (out.size() + read > VpnProfile.MAX_BYTES) throw new VpnProfile.Invalid("format");
                out.write(buffer, 0, read);
            }
            return new String(out.toByteArray(), StandardCharsets.UTF_8);
        } catch (Exception e) {
            throw new VpnProfile.Invalid("import");
        }
    }
}
