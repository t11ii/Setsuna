package io.github.t11ii.setsuna;

import android.graphics.Bitmap;
import java.io.IOException;

/** Each document is owned by one worker. Its cancellation cookie may be signalled by the UI. */
final class NativePdf {
    static { System.loadLibrary("setsuna"); }
    private NativePdf() {}

    static native long open(int borrowedSeekableFd) throws IOException;
    static native int count(long document);
    static native double ratio(long document, int page) throws IOException;
    static native void close(long document);
    static native long cookie();
    static native void cancel(long cookie);
    static native void freeCookie(long cookie);
    static native boolean render(long document, int page, int fullWidth, int fullHeight,
            int cropX, int cropY, Bitmap target, long cookie) throws IOException;
}
