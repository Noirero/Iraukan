package com.meteor.kikoeruflutter;

import static com.meteor.kikoeruflutter.DocumentSaveSession.Outcome.CANCELLED;
import static com.meteor.kikoeruflutter.DocumentSaveSession.Outcome.FAILED;
import static com.meteor.kikoeruflutter.DocumentSaveSession.Outcome.SAVED;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public final class DocumentSaveSessionTest {
    private static final byte[] PAYLOAD = "ログ café 🎧".getBytes(StandardCharsets.UTF_8);
    private static int passed;

    private final ArrayDeque<Runnable> writes = new ArrayDeque<>();
    private final ArrayDeque<Runnable> callbacks = new ArrayDeque<>();
    private final List<DocumentSaveSession.Outcome> results = new ArrayList<>();
    private final DocumentSaveSession session = new DocumentSaveSession(writes::add, callbacks::add);

    private DocumentSaveSession.Request begin() {
        return session.begin(PAYLOAD, results::add);
    }

    private void finishWrite() {
        writes.remove().run();
        check(results.isEmpty());
        callbacks.remove().run();
    }

    private static void check(boolean valid) {
        if (!valid) throw new AssertionError("Document save contract was violated");
    }

    private static void test(String name, Runnable check) {
        try {
            check.run();
        } catch (AssertionError failure) {
            throw new AssertionError(name, failure);
        }
        passed++;
        System.out.println("PASS: " + name);
    }

    public static void main(String[] args) {
        test("null output stream is a failure", () -> {
            var test = new DocumentSaveSessionTest();
            test.session.picked(test.begin(), false, () -> null);
            test.finishWrite();
            check(test.results.equals(List.of(FAILED)));
        });
        test("stream open exception is a failure", () -> {
            var test = new DocumentSaveSessionTest();
            test.session.picked(test.begin(), false, () -> {
                throw new SecurityException("synthetic permission failure");
            });
            test.finishWrite();
            check(test.results.equals(List.of(FAILED)));
        });
        for (String stage : List.of("write", "flush", "close")) {
            test(stage + " exception is a failure", () -> {
                var test = new DocumentSaveSessionTest();
                var events = new ArrayList<String>();
                test.session.picked(test.begin(), false, () -> new OutputStream() {
                    private int count;

                    @Override
                    public void write(int value) throws IOException {
                        if (++count == 2 && stage.equals("write")) throw new IOException();
                    }

                    @Override
                    public void flush() throws IOException {
                        if (stage.equals("flush")) throw new IOException();
                    }

                    @Override
                    public void close() throws IOException {
                        events.add("closed");
                        if (stage.equals("close")) throw new IOException();
                    }
                });
                test.finishWrite();
                check(test.results.equals(List.of(FAILED)));
                check(events.equals(List.of("closed")));
            });
        }
        test("invalid or missing picker result fails without opening a stream", () -> {
            var test = new DocumentSaveSessionTest();
            test.session.picked(test.begin(), false, null);
            check(test.writes.isEmpty() && test.results.equals(List.of(FAILED)));
        });
        test("user cancellation never opens a stream", () -> {
            var test = new DocumentSaveSessionTest();
            test.session.picked(test.begin(), true, () -> {
                throw new AssertionError("cancel opened the stream");
            });
            check(test.writes.isEmpty() && test.results.equals(List.of(CANCELLED)));
        });
        test("saved follows exact bytes, flush and close", () -> {
            var test = new DocumentSaveSessionTest();
            var events = new ArrayList<String>();
            var stream = new ByteArrayOutputStream() {
                @Override
                public void flush() {
                    check(Arrays.equals(toByteArray(), PAYLOAD));
                    events.add("flushed");
                }

                @Override
                public void close() {
                    events.add("closed");
                }
            };
            test.session.picked(test.begin(), false, () -> stream);
            test.finishWrite();
            check(events.equals(List.of("flushed", "closed")));
            check(test.results.equals(List.of(SAVED)));
        });
        test("duplicate request and duplicate picker callback cannot write twice", () -> {
            var test = new DocumentSaveSessionTest();
            var request = test.begin();
            check(test.begin() == null && test.results.equals(List.of(FAILED)));
            test.results.clear();
            test.session.picked(request, false, ByteArrayOutputStream::new);
            check(test.begin() == null && test.results.equals(List.of(FAILED)));
            test.results.clear();
            test.session.picked(request, true, null);
            check(test.writes.size() == 1);
            test.finishWrite();
            check(test.results.equals(List.of(SAVED)));
        });
        test("expired picker cannot complete a later request", () -> {
            var test = new DocumentSaveSessionTest();
            var expired = test.begin();
            test.session.picked(expired, false, null);
            var current = test.begin();
            test.session.picked(expired, false, ByteArrayOutputStream::new);
            check(test.writes.isEmpty());
            test.session.picked(current, true, null);
            check(test.results.equals(List.of(FAILED, CANCELLED)));
        });
        test("detached activity completes pending picker only once", () -> {
            var test = new DocumentSaveSessionTest();
            var request = test.begin();
            test.session.close();
            test.session.picked(request, false, ByteArrayOutputStream::new);
            check(test.writes.isEmpty() && test.results.equals(List.of(FAILED)));
            check(test.begin() == null && test.results.equals(List.of(FAILED, FAILED)));
        });
        test("write completion after activity detach cannot report success", () -> {
            var test = new DocumentSaveSessionTest();
            test.session.picked(test.begin(), false, ByteArrayOutputStream::new);
            test.writes.remove().run();
            test.session.close();
            test.callbacks.remove().run();
            check(test.results.equals(List.of(FAILED)));
        });
        System.out.println("Document save JVM tests: " + passed + " passed");
    }
}
