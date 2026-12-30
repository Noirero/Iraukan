package com.meteor.kikoeruflutter;

import java.io.IOException;
import java.io.OutputStream;
import java.util.concurrent.Executor;
import java.util.concurrent.RejectedExecutionException;
import java.util.function.Consumer;

/** Owns one save at a time. State and callbacks are confined to the UI thread. */
final class DocumentSaveSession {
    enum Outcome { SAVED, CANCELLED, FAILED }

    interface StreamOpener {
        OutputStream open() throws IOException;
    }

    static final class Request {
        private final byte[] bytes;
        private final Consumer<Outcome> reply;
        private boolean writing;

        private Request(byte[] bytes, Consumer<Outcome> reply) {
            this.bytes = bytes;
            this.reply = reply;
        }
    }

    private final Executor worker;
    private final Executor ui;
    private Request pending;
    private boolean closed;

    DocumentSaveSession(Executor worker, Executor ui) {
        this.worker = worker;
        this.ui = ui;
    }

    Request begin(byte[] bytes, Consumer<Outcome> reply) {
        if (closed || pending != null) {
            reply.accept(Outcome.FAILED);
            return null;
        }
        pending = new Request(bytes, reply);
        return pending;
    }

    void picked(Request request, boolean cancelled, StreamOpener opener) {
        if (request != pending || request.writing) return;
        if (cancelled || opener == null) {
            finish(request, cancelled ? Outcome.CANCELLED : Outcome.FAILED);
            return;
        }

        request.writing = true;
        try {
            worker.execute(() -> {
                Outcome outcome = write(request.bytes, opener);
                ui.execute(() -> finish(request, outcome));
            });
        } catch (RejectedExecutionException ignored) {
            finish(request, Outcome.FAILED);
        }
    }

    void close() {
        closed = true;
        if (pending != null) finish(pending, Outcome.FAILED);
    }

    private void finish(Request request, Outcome outcome) {
        if (request != pending) return;
        pending = null;
        request.reply.accept(outcome);
    }

    private static Outcome write(byte[] bytes, StreamOpener opener) {
        try (OutputStream stream = opener.open()) {
            if (stream == null) return Outcome.FAILED;
            stream.write(bytes);
            stream.flush();
        } catch (Exception ignored) {
            return Outcome.FAILED;
        }
        return Outcome.SAVED;
    }
}
