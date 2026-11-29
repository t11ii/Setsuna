// SPDX-License-Identifier: AGPL-3.0-only
package io.github.t11ii.setsuna;

/** Continuous PDF layout. The owning UI thread calls all methods, including dispose. */
public final class Viewport {
    static {
        System.loadLibrary("setsuna");
    }

    private Viewport() {}

    public static native long create(int pages, int width, int height, float density, double firstRatio);
    public static native void dispose(long handle);
    public static native void resize(long handle, int width, int height);
    public static native void setRatio(long handle, int page, double widthOverHeight);
    public static native void scrollBy(long handle, double dx, double dy);
    public static native void pinch(long handle, double oldX, double oldY, double newX, double newY, double factor);
    public static native void goTo(long handle, int pageZeroBased);
    public static native int page(long handle);
    public static native double zoom(long handle);
    public static native long generation(long handle);

    /** Rows contain page, left, top, full width/height, crop x/y/width/height, and visible (0 or 1). */
    public static native int[] plan(long handle);
}
