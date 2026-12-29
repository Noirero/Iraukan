package com.meteor.kikoeruflutter;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Intent;
import android.net.Uri;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.provider.DocumentsContract;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** One short-lived SAF grant. Only a newly created document can be written. */
final class MigrationDocument {
    private static final int PICK = 0x4562;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final ContentResolver resolver;
    private MethodChannel.Result pending;
    private boolean exporting;
    private Uri selected, created;
    private OutputStream output;
    private InputStream input;
    private String name;

    MigrationDocument(ContentResolver resolver) { this.resolver = resolver; }

    void pick(Activity activity, boolean export, MethodChannel.Result result) {
        if (activity == null || pending != null || selected != null) {
            result.error("busy", null, null);
            return;
        }
        Intent intent = new Intent(export ? Intent.ACTION_OPEN_DOCUMENT_TREE : Intent.ACTION_OPEN_DOCUMENT);
        if (!export) intent.addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
        activity.startActivityForResult(intent, PICK);
        exporting = export;
        pending = result;
    }

    boolean handle(int code, int status, Intent data) {
        if (code != PICK) return false;
        MethodChannel.Result result = pending;
        pending = null;
        if (result == null) return true;
        Uri uri = data == null ? null : data.getData();
        if (status != Activity.RESULT_OK || uri == null) {
            result.success(false);
            return true;
        }
        try {
            selected = checkedDocument(uri, exporting);
            result.success(true);
        } catch (RuntimeException e) {
            result.error("primary", null, null);
        }
        return true;
    }

    static Uri checkedDocument(Uri uri, boolean export) {
        // Free-space accounting is reliable only on the local primary volume.
        if (!"content".equals(uri.getScheme()) ||
                !"com.android.externalstorage.documents".equals(uri.getAuthority())) {
            throw new IllegalArgumentException();
        }
        String id = export ? DocumentsContract.getTreeDocumentId(uri) : DocumentsContract.getDocumentId(uri);
        if (!id.startsWith("primary:") || id.contains("\\") || id.indexOf('\0') >= 0 ||
                (!export && !id.endsWith(".hiraukan"))) {
            throw new IllegalArgumentException();
        }
        for (String segment : id.substring(8).split("/", -1)) {
            if (segment.isEmpty() || segment.equals(".") || segment.equals("..")) {
                throw new IllegalArgumentException();
            }
        }
        return export ? DocumentsContract.buildDocumentUriUsingTree(uri, id) : uri;
    }

    void run(MethodCall call, MethodChannel.Result result) {
        worker.execute(() -> {
            try {
                Object value = execute(call);
                main.post(() -> result.success(value));
            } catch (Exception error) {
                main.post(() -> result.error("document", null, null));
            }
        });
    }

    private Object execute(MethodCall call) throws IOException {
        if (call.method.equals("migrationClose")) {
            close();
            return null;
        }
        if (selected == null) throw new IOException();
        switch (call.method) {
            case "migrationSpace":
                return Environment.getExternalStorageDirectory().getUsableSpace();
            case "migrationCreate":
                if (!exporting || created != null) throw new IOException();
                name = "Hiraukan-" + UUID.randomUUID() + ".hiraukan";
                created = DocumentsContract.createDocument(resolver, selected, "application/octet-stream", name + ".partial");
                if (created == null) throw new IOException();
                output = resolver.openOutputStream(created, "w");
                if (output == null) throw new IOException();
                return null;
            case "migrationWrite":
                output.write((byte[]) call.arguments);
                return null;
            case "migrationRewind":
                if (output != null) output.close();
                output = null;
                if (input != null) input.close();
                input = resolver.openInputStream(exporting ? created : selected);
                if (input == null) throw new IOException();
                return null;
            case "migrationRead":
                int size = (int) call.arguments;
                if (size < 1 || size > 1024 * 1024) throw new IOException();
                byte[] bytes = new byte[size];
                int n = 0;
                while (n < size) {
                    int read = input.read(bytes, n, size - n);
                    if (read < 0) break;
                    if (read == 0) throw new IOException();
                    n += read;
                }
                return n == size ? bytes : java.util.Arrays.copyOf(bytes, n);
            case "migrationPublish":
                if (!exporting || input == null || created == null) throw new IOException();
                input.close();
                input = null;
                Uri done = DocumentsContract.renameDocument(resolver, created, name);
                if (done == null) throw new IOException();
                return name;
            default:
                throw new IOException();
        }
    }

    private void close() {
        try { if (input != null) input.close(); } catch (IOException ignored) {}
        try { if (output != null) output.close(); } catch (IOException ignored) {}
        input = null;
        output = null;
        selected = created = null;
    }

    void detach() {
        if (pending != null) pending.success(false);
        pending = null;
        worker.execute(this::close);
        worker.shutdown();
    }
}
