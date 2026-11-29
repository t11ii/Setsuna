package io.github.t11ii.setsuna;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.net.Uri;
import android.os.Bundle;
import android.util.SparseArray;
import android.util.TypedValue;
import android.view.GestureDetector;
import android.view.MotionEvent;
import android.view.View;
import android.view.accessibility.AccessibilityNodeInfo;
import android.widget.OverScroller;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;

import io.github.t11ii.setsuna.RenderSession.Job;

final class PdfView extends View implements RenderSession.Listener {
    interface Events {
        void opening(boolean showingDocument);
        void ready();
        void pageChanged(int page, int total);
        void failed(String reason, boolean showingDocument);
    }

    static final int SURFACE = Color.rgb(25, 28, 31);
    private static final int ROW = 10;
    private static final int TILE_SIZE = 640;
    private static final int ZOOM_IN = 0x7f0c7101;
    private static final int ZOOM_OUT = 0x7f0c7102;
    private static final int MIB = 1024 * 1024;
    private static final int[] NO_ROWS = {};
    private static final double A4 = 210.0 / 297.0;

    /** Hardware display lists may still reference evicted images. Let the GC release them. */
    private static final class Cache<K> {
        final int limit, maxEntries;
        final LinkedHashMap<K, Bitmap> entries = new LinkedHashMap<>(16, 0.75f, true);
        int bytes;

        Cache(int limit, int maxEntries) {
            this.limit = limit;
            this.maxEntries = maxEntries;
        }

        void put(K key, Bitmap bitmap) {
            Bitmap previous = entries.put(key, bitmap);
            if (previous != null) bytes -= previous.getAllocationByteCount();
            bytes += bitmap.getAllocationByteCount();
            Iterator<Bitmap> oldest = entries.values().iterator();
            while ((bytes > limit || entries.size() > maxEntries) && oldest.hasNext()) {
                bytes -= oldest.next().getAllocationByteCount();
                oldest.remove();
            }
        }

        void clear() {
            entries.clear();
            bytes = 0;
        }
    }

    private final Events events;
    private final Cache<Integer> previews;
    private final Cache<Job> tiles;
    private final SparseArray<Double> ratios = new SparseArray<>();
    private final LinkedHashSet<Job> failures = new LinkedHashSet<>();
    private final Paint imagePaint = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final Paint paper = new Paint();
    private final Paint messagePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF destination = new RectF();
    private final GestureDetector gestures;
    private final OverScroller fling;

    private RenderSession active, pending;
    private Bundle pendingPosition, restoreAfterMeasure, reattachState;
    private long viewport;
    private int[] plan = NO_ROWS;
    private int pages, currentPage = -1, zoomPercent = -1;
    private double firstRatio = A4;
    private boolean destroyed;
    private int lastFlingX, lastFlingY;
    private int fingerA = -1, fingerB = -1;
    private boolean hadTwoFingers;
    private double focusX, focusY, initialSpan, initialZoom;

    PdfView(Context context, Events events) {
        super(context);
        this.events = events;
        int memory = (int) Math.max(10L * MIB,
                Math.min(48L * MIB, Runtime.getRuntime().maxMemory() / 5));
        previews = new Cache<>(memory / 3, 32);
        tiles = new Cache<>(memory - previews.limit, 96);
        paper.setColor(Color.WHITE);
        messagePaint.setColor(Color.DKGRAY);
        messagePaint.setTextAlign(Paint.Align.CENTER);
        messagePaint.setTextSize(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 15,
                getResources().getDisplayMetrics()));
        setBackgroundColor(SURFACE);
        setFocusable(true);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        setContentDescription("PDF document");
        fling = new OverScroller(context);
        gestures = new GestureDetector(context, new GestureDetector.SimpleOnGestureListener() {
            @Override public boolean onDown(MotionEvent event) { return true; }

            @Override public boolean onScroll(MotionEvent first, MotionEvent now, float dx, float dy) {
                if (viewport == 0 || now.getPointerCount() != 1) return false;
                scrollDocument(dx, dy);
                return true;
            }

            @Override public boolean onFling(MotionEvent first, MotionEvent last, float vx, float vy) {
                if (viewport == 0 || hadTwoFingers) return false;
                lastFlingX = 0;
                lastFlingY = 0;
                int limit = Integer.MAX_VALUE / 4;
                fling.fling(0, 0, Math.round(-vx), Math.round(-vy), -limit, limit, -limit, limit);
                updateWork();
                postInvalidateOnAnimation();
                return true;
            }

            @Override public boolean onDoubleTap(MotionEvent event) {
                if (viewport == 0) return false;
                double zoom = Viewport.zoom(viewport);
                zoomAt(event.getX(), event.getY(), zoom > 1.05 ? 1.0 / zoom : 2.0);
                return true;
            }
        });
        gestures.setIsLongpressEnabled(false);
    }

    int pageCount() { return pages; }
    int currentPage() { return Math.max(0, currentPage); }

    void open(Uri uri, int flags, Bundle position) {
        if (destroyed) return;
        stopFling();
        if (pending != null) pending.close();
        if (active != null) active.request(Collections.emptyList());
        pendingPosition = position;
        pending = new RenderSession(getContext(), uri, flags, this);
        events.opening(active != null);
        pending.start();
    }

    @Override public void opened(RenderSession session, int count, double initialRatio) {
        if (pending != session) return;
        clearActive();
        active = session;
        pending = null;
        pages = count;
        firstRatio = validRatio(initialRatio) ? initialRatio : A4;
        ratios.put(0, firstRatio);
        restoreAfterMeasure = pendingPosition;
        pendingPosition = null;
        createViewport();
        if (active != null) events.ready();
    }

    @Override public void openFailed(RenderSession session, String reason) {
        if (pending != session) return;
        pending.close();
        pending = null;
        pendingPosition = null;
        events.failed(reason, active != null);
        updateWork();
    }

    private static boolean validRatio(double ratio) {
        return Double.isFinite(ratio) && ratio > 0;
    }

    private void createViewport() {
        if (active == null || viewport != 0 || getWidth() <= 0 || getHeight() <= 0) return;
        viewport = Viewport.create(pages, getWidth(), getHeight(),
                getResources().getDisplayMetrics().density, firstRatio);
        if (viewport == 0) {
            clearActive();
            events.failed("There is not enough memory to display the document.", false);
            return;
        }
        restoreAnchor(restoreAfterMeasure);
        if (restoreAfterMeasure != null && ratios.get(restoreAfterMeasure.getInt("page")) != null) {
            restoreAfterMeasure = null;
        }
        refreshGeometry();
    }

    private void clearActive() {
        if (active != null) active.close();
        active = null;
        if (viewport != 0) Viewport.dispose(viewport);
        viewport = 0;
        pages = 0;
        currentPage = -1;
        zoomPercent = -1;
        plan = NO_ROWS;
        previews.clear();
        tiles.clear();
        ratios.clear();
        failures.clear();
        restoreAfterMeasure = null;
    }

    private void refreshGeometry() {
        if (viewport == 0) return;
        plan = Viewport.plan(viewport);
        int page = Viewport.page(viewport);
        int percent = (int) Math.round(Viewport.zoom(viewport) * 100);
        if (page != currentPage || percent != zoomPercent) {
            setContentDescription("PDF document, page " + (page + 1) + " of " + pages
                    + ", zoom " + percent + "%");
            zoomPercent = percent;
        }
        if (page != currentPage) {
            currentPage = page;
            events.pageChanged(page, pages);
        }
        invalidate();
        updateWork();
    }

    @Override protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
        super.onSizeChanged(width, height, oldWidth, oldHeight);
        if (width <= 0 || height <= 0 || active == null) return;
        if (viewport == 0) {
            createViewport();
        } else {
            Viewport.resize(viewport, width, height);
            refreshGeometry();
        }
    }

    void goTo(int page) {
        if (viewport == 0) return;
        restoreAfterMeasure = null;
        stopFling();
        Viewport.goTo(viewport, page);
        refreshGeometry();
    }

    private void scrollDocument(double dx, double dy) {
        restoreAfterMeasure = null;
        long before = Viewport.generation(viewport);
        Viewport.scrollBy(viewport, dx, dy);
        if (before != Viewport.generation(viewport)) refreshGeometry();
    }

    private void zoomAt(double x, double y, double factor) {
        restoreAfterMeasure = null;
        Viewport.pinch(viewport, x, y, x, y, factor);
        refreshGeometry();
    }

    private void beginPinch(MotionEvent event, int lifted) {
        fingerA = -1;
        fingerB = -1;
        for (int i = 0; i < event.getPointerCount(); i++) {
            if (i == lifted) continue;
            if (fingerA < 0) {
                fingerA = event.getPointerId(i);
            } else {
                fingerB = event.getPointerId(i);
                break;
            }
        }
        if (fingerB >= 0) {
            hadTwoFingers = true;
            movePinch(event, false);
        }
    }

    private void movePinch(MotionEvent event, boolean apply) {
        int a = event.findPointerIndex(fingerA);
        int b = event.findPointerIndex(fingerB);
        if (a < 0 || b < 0) return;
        double ax = event.getX(a), ay = event.getY(a);
        double bx = event.getX(b), by = event.getY(b);
        double x = (ax + bx) / 2, y = (ay + by) / 2;
        double distance = Math.hypot(ax - bx, ay - by);
        if (!apply || initialSpan < 1) {
            initialSpan = distance;
            initialZoom = Viewport.zoom(viewport);
        } else if (distance >= 1) {
            // Derive the scale from the initial grip even after crossing a zoom limit.
            double target = initialZoom * distance / initialSpan;
            restoreAfterMeasure = null;
            Viewport.pinch(viewport, focusX, focusY, x, y, target / Viewport.zoom(viewport));
            refreshGeometry();
        }
        focusX = x;
        focusY = y;
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        if (viewport == 0) return false;
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_DOWN) {
            stopFling();
            fingerA = fingerB = -1;
            hadTwoFingers = false;
        } else if (action == MotionEvent.ACTION_POINTER_DOWN || action == MotionEvent.ACTION_POINTER_UP) {
            // Pointer transitions still contain the old pair's final coordinates.
            if (fingerB >= 0) movePinch(event, true);
            beginPinch(event, action == MotionEvent.ACTION_POINTER_UP ? event.getActionIndex() : -1);
            updateWork();
        } else if (action == MotionEvent.ACTION_MOVE && fingerB >= 0) {
            movePinch(event, true);
        }
        gestures.onTouchEvent(event);
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
            fingerA = fingerB = -1;
            updateWork();
        }
        return true;
    }

    private void stopFling() {
        if (!fling.isFinished()) fling.forceFinished(true);
    }

    @Override public void computeScroll() {
        if (viewport == 0 || !fling.computeScrollOffset()) return;
        int x = fling.getCurrX(), y = fling.getCurrY();
        int dx = x - lastFlingX, dy = y - lastFlingY;
        lastFlingX = x;
        lastFlingY = y;
        long before = Viewport.generation(viewport);
        if (dx != 0 || dy != 0) {
            scrollDocument(dx, dy);
            if (before == Viewport.generation(viewport)) stopFling();
        }
        if (fling.isFinished()) updateWork();
        else postInvalidateOnAnimation();
    }

    private Job previewFor(int page, double ratio, int priority) {
        double width = Math.max(1, getWidth());
        double height = width * Math.min(8191.0, 1.0 / ratio);
        height = Math.max(1.0, height);
        double pixels = Math.min(1_300_000.0, previews.limit / 12.0);
        double scale = Math.min(1.0, Math.min(1536.0 / Math.max(width, height),
                Math.sqrt(pixels / (width * height))));
        int w = Math.max(1, (int) Math.floor(width * scale));
        int h = Math.max(1, (int) Math.floor(height * scale));
        return Job.preview(page, w, h, priority);
    }

    private static final class Candidate {
        final Job job;
        final double distance;

        Candidate(Job job, double distance) {
            this.job = job;
            this.distance = distance;
        }
    }

    private void collectTiles(int row, List<Candidate> result) {
        int page = plan[row], left = plan[row + 1], top = plan[row + 2];
        int width = plan[row + 3], height = plan[row + 4];
        int x = plan[row + 5], y = plan[row + 6];
        long x0 = Math.max(x, -(long) left), y0 = Math.max(y, -(long) top);
        long x1 = Math.min((long) x + plan[row + 7], (long) getWidth() - left);
        long y1 = Math.min((long) y + plan[row + 8], (long) getHeight() - top);
        if (x0 >= x1 || y0 >= y1) return;
        for (long ty = y0 / TILE_SIZE * TILE_SIZE; ty < y1; ty += TILE_SIZE) {
            for (long tx = x0 / TILE_SIZE * TILE_SIZE; tx < x1; tx += TILE_SIZE) {
                int w = Math.min(TILE_SIZE, width - (int) tx);
                int h = Math.min(TILE_SIZE, height - (int) ty);
                if (w <= 0 || h <= 0) continue;
                Job job = new Job(Job.TILE, page, width, height, (int) tx, (int) ty, w, h, 1);
                double dx = left + (double) tx + w / 2.0 - getWidth() / 2.0;
                double dy = top + (double) ty + h / 2.0 - getHeight() / 2.0;
                result.add(new Candidate(job, dx * dx + dy * dy));
            }
        }
    }

    private void updateWork() {
        if (active == null || viewport == 0 || pending != null) return;
        List<Job> jobs = new ArrayList<>(), prefetch = new ArrayList<>();
        List<Candidate> detail = new ArrayList<>();
        boolean sharp = fingerB < 0 && fling.isFinished();
        int baseBytes = 0, baseEntries = 0;
        for (int row = 0; row < plan.length; row += ROW) {
            int page = plan[row];
            boolean visible = plan[row + 9] != 0;
            int priority = visible ? 0 : 2;
            List<Job> target = visible ? jobs : prefetch;
            Double ratio = ratios.get(page);
            if (ratio == null) {
                target.add(Job.metrics(page, priority));
                continue;
            }
            Job job = previewFor(page, ratio, priority);
            int cost = 4 * job.width * job.height;
            if (baseBytes + cost <= previews.limit && baseEntries < previews.maxEntries) {
                baseBytes += cost;
                baseEntries++;
                Bitmap previous = previews.entries.get(page);
                if ((previous == null || previous.getWidth() < job.width
                        || previous.getHeight() < job.height) && !failures.contains(job)) {
                    target.add(job);
                }
            }
            if (visible && sharp && (plan[row + 3] > job.width * 1.08
                    || plan[row + 4] > job.height * 1.08)) collectTiles(row, detail);
        }
        detail.sort((a, b) -> Double.compare(a.distance, b.distance));
        int tileBytes = 0, tileEntries = 0;
        for (Candidate candidate : detail) {
            Job job = candidate.job;
            int cost = 4 * job.width * job.height;
            if (tileBytes + cost > tiles.limit || tileEntries == tiles.maxEntries) continue;
            tileBytes += cost;
            tileEntries++;
            if (tiles.entries.get(job) == null && !failures.contains(job)) jobs.add(job);
        }
        jobs.addAll(prefetch);
        active.request(jobs);
    }

    @Override public void completed(RenderSession session, Job job, double ratio,
                                    Bitmap bitmap, boolean failed) {
        if (session != active || viewport == 0) return;
        if (job.kind == Job.METRICS) {
            double measured = validRatio(ratio) ? ratio : firstRatio;
            ratios.put(job.page, measured);
            Viewport.setRatio(viewport, job.page, measured);
            if (restoreAfterMeasure != null && restoreAfterMeasure.getInt("page") == job.page) {
                restoreAnchor(restoreAfterMeasure);
                restoreAfterMeasure = null;
            }
            refreshGeometry();
            return;
        }
        if (failed) {
            if (failures.size() >= 128) failures.remove(failures.iterator().next());
            failures.add(job);
        } else if (bitmap != null) {
            if (job.kind == Job.PREVIEW) previews.put(job.page, bitmap);
            else tiles.put(job, bitmap);
        }
        invalidate();
        updateWork();
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        for (int row = 0; row < plan.length; row += ROW) {
            if (plan[row + 9] == 0) continue;
            int page = plan[row], left = plan[row + 1], top = plan[row + 2];
            int width = plan[row + 3], height = plan[row + 4];
            destination.set(left, top, (float) ((double) left + width), (float) ((double) top + height));
            canvas.save();
            canvas.clipRect(destination);
            canvas.drawRect(destination, paper);
            Bitmap preview = previews.entries.get(page);
            if (preview != null) canvas.drawBitmap(preview, null, destination, imagePaint);
            else if (baseFailed(page)) {
                canvas.drawText("Couldn’t display page " + (page + 1), getWidth() / 2f,
                        Math.max(30, top + 35 * getResources().getDisplayMetrics().density), messagePaint);
            }
            drawTiles(canvas, page, left, top, width, height, false);
            drawTiles(canvas, page, left, top, width, height, true);
            canvas.restore();
        }
    }

    private boolean baseFailed(int page) {
        for (Job job : failures) if (job.kind == Job.PREVIEW && job.page == page) return true;
        return false;
    }

    private void drawTiles(Canvas canvas, int page, int left, int top, int width, int height,
                           boolean exact) {
        for (Map.Entry<Job, Bitmap> entry : tiles.entries.entrySet()) {
            Job tile = entry.getKey();
            boolean sameScale = tile.fullWidth == width && tile.fullHeight == height;
            if (tile.page != page || sameScale != exact) continue;
            double sx = (double) width / tile.fullWidth, sy = (double) height / tile.fullHeight;
            double x = left + tile.x * sx, y = top + tile.y * sy;
            destination.set((float) x, (float) y, (float) (x + tile.width * sx),
                    (float) (y + tile.height * sy));
            if (destination.right <= 0 || destination.bottom <= 0
                    || destination.left >= getWidth() || destination.top >= getHeight()) continue;
            canvas.drawBitmap(entry.getValue(), null, destination, imagePaint);
        }
    }

    Bundle saveState() {
        if (reattachState != null) return reattachState;
        RenderSession session = pending != null ? pending : active;
        if (session == null) return null;
        Bundle state = new Bundle();
        state.putString("uri", session.uri.toString());
        state.putInt("flags", session.flags);
        Bundle position = pending != null ? pendingPosition : captureAnchor();
        if (position != null) state.putBundle("position", position);
        return state;
    }

    private Bundle captureAnchor() {
        if (restoreAfterMeasure != null) return restoreAfterMeasure;
        if (viewport == 0) return null;
        Bundle position = new Bundle();
        position.putInt("page", currentPage());
        position.putDouble("zoom", Viewport.zoom(viewport));
        for (int row = 0; row < plan.length; row += ROW) {
            if (plan[row] != currentPage || plan[row + 9] == 0) continue;
            position.putDouble("x", (getWidth() / 2.0 - plan[row + 1]) / plan[row + 3]);
            position.putDouble("y", -(double) plan[row + 2] / plan[row + 4]);
            break;
        }
        return position;
    }

    private void restoreAnchor(Bundle position) {
        if (position == null || viewport == 0) return;
        int page = Math.max(0, Math.min(pages - 1, position.getInt("page")));
        double center = getWidth() / 2.0;
        double factor = position.getDouble("zoom", 1.0) / Viewport.zoom(viewport);
        Viewport.pinch(viewport, center, 0, center, 0, factor);
        Viewport.goTo(viewport, page);
        if (!position.containsKey("y")) return;
        int[] rows = Viewport.plan(viewport);
        for (int row = 0; row < rows.length; row += ROW) {
            if (rows[row] == page && rows[row + 9] != 0) {
                double dx = rows[row + 1] + position.getDouble("x", 0.5) * rows[row + 3] - center;
                double dy = rows[row + 2] + position.getDouble("y") * rows[row + 4];
                Viewport.scrollBy(viewport, dx, dy);
                break;
            }
        }
    }

    @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info) {
        super.onInitializeAccessibilityNodeInfo(info);
        if (viewport == 0) return;
        info.setScrollable(true);
        info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD);
        info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD);
        info.addAction(new AccessibilityNodeInfo.AccessibilityAction(ZOOM_IN, "Zoom in"));
        info.addAction(new AccessibilityNodeInfo.AccessibilityAction(ZOOM_OUT, "Zoom out"));
    }

    @Override public boolean performAccessibilityAction(int action, Bundle arguments) {
        if (viewport != 0) {
            if (action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                    || action == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD) {
                double dy = getHeight() * 0.85;
                scrollDocument(0, action == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD ? dy : -dy);
                return true;
            }
            if (action == ZOOM_IN || action == ZOOM_OUT) {
                zoomAt(getWidth() / 2.0, getHeight() / 2.0, action == ZOOM_IN ? 1.5 : 1 / 1.5);
                return true;
            }
        }
        return super.performAccessibilityAction(action, arguments);
    }

    void restoreState(Bundle state) {
        if (state != null && state.getString("uri") != null) {
            open(Uri.parse(state.getString("uri")), state.getInt("flags"), state.getBundle("position"));
        }
    }

    private void releaseHandles() {
        stopFling();
        if (pending != null) pending.close();
        pending = null;
        pendingPosition = null;
        clearActive();
    }

    void destroy() {
        destroyed = true;
        reattachState = null;
        releaseHandles();
    }

    @Override protected void onDetachedFromWindow() {
        if (!destroyed) {
            reattachState = saveState();
            releaseHandles();
        }
        super.onDetachedFromWindow();
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        Bundle previous = reattachState;
        reattachState = null;
        if (!destroyed) restoreState(previous);
    }
}
