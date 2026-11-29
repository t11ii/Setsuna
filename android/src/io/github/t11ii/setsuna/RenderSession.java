package io.github.t11ii.setsuna;

import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.net.Uri;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;
import android.util.Log;

import java.io.File;
import java.io.IOException;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Owns one document. All MuPDF operations except cookie cancellation use RENDER. */
final class RenderSession {
    interface Listener {
        void opened(RenderSession session, int pages, double firstRatio);
        void openFailed(RenderSession session, String reason);
        void completed(RenderSession session, Job job, double ratio, Bitmap bitmap, boolean failed);
    }

    static final class Job {
        static final int METRICS = 0;
        static final int PREVIEW = 1;
        static final int TILE = 2;

        final int kind, page, fullWidth, fullHeight, x, y, width, height, priority;

        Job(int kind, int page, int fullWidth, int fullHeight, int x, int y,
            int width, int height, int priority) {
            this.kind = kind;
            this.page = page;
            this.fullWidth = fullWidth;
            this.fullHeight = fullHeight;
            this.x = x;
            this.y = y;
            this.width = width;
            this.height = height;
            this.priority = priority;
        }

        static Job metrics(int page, int priority) {
            return new Job(METRICS, page, 0, 0, 0, 0, 0, 0, priority);
        }

        static Job preview(int page, int width, int height, int priority) {
            return new Job(PREVIEW, page, width, height, 0, 0, width, height, priority);
        }

        @Override public boolean equals(Object other) {
            if (!(other instanceof Job)) return false;
            Job job = (Job) other;
            return kind == job.kind && page == job.page && fullWidth == job.fullWidth
                    && fullHeight == job.fullHeight && x == job.x && y == job.y
                    && width == job.width && height == job.height;
        }

        @Override public int hashCode() {
            int hash = kind * 31 + page;
            hash = 31 * hash + fullWidth;
            hash = 31 * hash + fullHeight;
            hash = 31 * hash + x;
            hash = 31 * hash + y;
            return 31 * (31 * hash + width) + height;
        }
    }

    private static final ExecutorService RENDER = Executors.newSingleThreadExecutor(
            runnable -> new Thread(runnable, "Setsuna PDF renderer"));
    private static final ExecutorService INPUT = Executors.newCachedThreadPool(
            runnable -> new Thread(runnable, "Setsuna PDF input"));
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Context context;
    final Uri uri;
    final int flags;

    // Main-thread scheduler, with at most one worker result awaiting delivery.
    private Listener listener;
    private List<Job> wanted = Collections.emptyList();
    private Job scheduled;
    private volatile boolean closed;
    private final CancellationSignal opening = new CancellationSignal();

    // The lock serializes cancel and free; it is never held while rendering.
    private final Object cookieLock = new Object();
    private boolean obsolete;
    private long activeCookie;

    // Only the serial renderer accesses these two handles.
    private long document;
    private ParcelFileDescriptor source;

    RenderSession(Context context, Uri uri, int flags, Listener listener) {
        this.context = context.getApplicationContext();
        this.uri = uri;
        this.flags = flags;
        this.listener = listener;
    }

    void start() {
        INPUT.execute(() -> {
            try {
                opening.throwIfCanceled();
                ContentResolver resolver = context.getContentResolver();
                if ((flags & Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION) != 0
                        && (flags & Intent.FLAG_GRANT_READ_URI_PERMISSION) != 0) {
                    try {
                        resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    } catch (SecurityException ignored) {
                        // Some VIEW grants last only as long as the receiving task.
                    }
                }
                ParcelFileDescriptor prepared = openSource(resolver);
                RENDER.execute(() -> openNative(prepared));
            } catch (IOException | RuntimeException error) {
                reportOpenFailure(error);
            }
        });
    }

    private ParcelFileDescriptor openSource(ContentResolver resolver) throws IOException {
        ParcelFileDescriptor input = resolver.openFileDescriptor(uri, "r", opening);
        if (input == null) throw new IOException("The document provider did not return a file.");
        boolean transferred = false;
        try {
            opening.throwIfCanceled();
            try {
                Os.lseek(input.getFileDescriptor(), 0, OsConstants.SEEK_CUR);
                transferred = true;
                return input;
            } catch (ErrnoException error) {
                if (error.errno != OsConstants.ESPIPE) throw error.rethrowAsIOException();
            }
            return copyStream(input);
        } finally {
            if (!transferred) closeFile(input);
        }
    }

    private ParcelFileDescriptor copyStream(ParcelFileDescriptor input) throws IOException {
        File file = File.createTempFile("setsuna", ".pdf", context.getCacheDir());
        ParcelFileDescriptor copy = null;
        boolean transferred = false;
        try {
            copy = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_WRITE);
            // Removing the name now also cleans up if the process exits mid-copy.
            if (!file.delete()) throw new IOException("Could not prepare temporary PDF storage.");
            StructPollfd poll = new StructPollfd();
            poll.fd = input.getFileDescriptor();
            poll.events = (short) OsConstants.POLLIN;
            StructPollfd[] wait = {poll};
            byte[] buffer = new byte[64 * 1024];
            while (!closed) {
                if (Os.poll(wait, 150) == 0) continue;
                int size = Os.read(poll.fd, buffer, 0, buffer.length);
                if (size == 0) break;
                int written = 0;
                while (written < size) {
                    int n = Os.write(copy.getFileDescriptor(), buffer, written, size - written);
                    if (n <= 0) throw new IOException("Could not cache the document stream.");
                    written += n;
                }
            }
            if (closed) throw new IOException("Opening was canceled.");
            input.checkError();
            Os.lseek(copy.getFileDescriptor(), 0, OsConstants.SEEK_SET);
            transferred = true;
            return copy;
        } catch (ErrnoException error) {
            throw error.rethrowAsIOException();
        } finally {
            if (!transferred) closeFile(copy);
            if (file.exists() && !file.delete()) Log.w("Setsuna", "Could not remove temporary input");
        }
    }

    private void openNative(ParcelFileDescriptor prepared) {
        if (closed) {
            closeFile(prepared);
            return;
        }
        source = prepared;
        try {
            document = NativePdf.open(prepared.getFd());
            if (document == 0) throw new IOException("The PDF could not be opened.");
            int pages = NativePdf.count(document);
            if (pages <= 0) throw new IOException("The PDF contains no pages.");
            double ratio = NativePdf.ratio(document, 0);
            main.post(() -> {
                if (listener != null) listener.opened(this, pages, ratio);
            });
        } catch (IOException | RuntimeException | OutOfMemoryError error) {
            closeNative();
            reportOpenFailure(error);
        }
    }

    private void reportOpenFailure(Throwable error) {
        if (closed) return;
        String detail = error.getLocalizedMessage();
        String message = detail == null || detail.trim().isEmpty()
                ? "Check that you can access the file and that it is a readable PDF." : detail;
        main.post(() -> {
            if (listener != null) listener.openFailed(this, message);
        });
    }

    /** New priorities replace the old list. Geometry-equivalent work can survive a pan. */
    void request(List<Job> jobs) {
        if (closed) return;
        wanted = jobs;
        if (scheduled != null) {
            int at = jobs.indexOf(scheduled);
            if (at < 0 || jobs.get(0).priority < jobs.get(at).priority) cancelJob();
        }
        dispatch();
    }

    private void dispatch() {
        if (closed || scheduled != null || wanted.isEmpty()) return;
        Job job = wanted.get(0);
        scheduled = job;
        synchronized (cookieLock) {
            obsolete = false;
        }
        RENDER.execute(() -> run(job));
    }

    private void cancelJob() {
        synchronized (cookieLock) {
            obsolete = true;
            if (activeCookie != 0) NativePdf.cancel(activeCookie);
        }
    }

    private void run(Job job) {
        Bitmap bitmap = null;
        double ratio = 0;
        boolean success = false;
        boolean failed = false;
        try {
            long cookie = 0;
            boolean execute;
            synchronized (cookieLock) {
                execute = !obsolete && !closed && document != 0;
                if (execute && job.kind != Job.METRICS) {
                    cookie = NativePdf.cookie();
                    if (cookie == 0) throw new OutOfMemoryError("PDF render cookie");
                    activeCookie = cookie;
                }
            }
            if (execute && job.kind == Job.METRICS) {
                ratio = NativePdf.ratio(document, job.page);
                success = true;
            } else if (execute) {
                bitmap = Bitmap.createBitmap(job.width, job.height, Bitmap.Config.ARGB_8888);
                success = NativePdf.render(document, job.page, job.fullWidth, job.fullHeight,
                        job.x, job.y, bitmap, cookie);
                failed = !success;
            }
        } catch (IOException | RuntimeException | OutOfMemoryError error) {
            failed = true;
            Log.w("Setsuna", "Could not read page " + (job.page + 1), error);
        } finally {
            synchronized (cookieLock) {
                if (activeCookie != 0) NativePdf.freeCookie(activeCookie);
                activeCookie = 0;
                if (obsolete || closed) {
                    success = false;
                    failed = false;
                }
            }
        }
        final boolean deliver = success || failed;
        final boolean resultFailed = failed;
        final double resultRatio = ratio;
        final Bitmap resultBitmap = success ? bitmap : null;
        if (!success && bitmap != null) bitmap.recycle();
        main.post(() -> {
            scheduled = null;
            if (deliver && listener != null && wanted.contains(job)) {
                listener.completed(this, job, resultRatio, resultBitmap, resultFailed);
            } else if (resultBitmap != null) {
                resultBitmap.recycle(); // Never submitted to a Canvas.
            }
            dispatch();
        });
    }

    void close() {
        if (closed) return;
        closed = true;
        listener = null;
        wanted = Collections.emptyList();
        cancelJob();
        INPUT.execute(opening::cancel);
        RENDER.execute(this::closeNative);
    }

    private void closeNative() {
        if (document != 0) NativePdf.close(document);
        document = 0;
        closeFile(source);
        source = null;
    }

    private static void closeFile(ParcelFileDescriptor fd) {
        if (fd == null) return;
        try {
            fd.close();
        } catch (IOException error) {
            Log.w("Setsuna", "Could not close PDF input", error);
        }
    }
}
